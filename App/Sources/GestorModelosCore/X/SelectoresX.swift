//
//  SelectoresX.swift — selectores del DOM de X y script de captura
//
//  Todo lo que depende de la maquetación de X vive aquí y lleva versión. El script solo
//  añade un botón «Guardar en Brida» a cada publicación visible, y solo en páginas de X. Actúa
//  únicamente con un clic del usuario (`isTrusted`): no se desplaza, no hace clic en nada de X
//  y no escribe en su cuenta. Si X cambia el DOM, ValidadorCapturaX lo reporta como
//  «captura de X no disponible».
//

import Foundation

public enum SelectoresX {
    /// Versión de los selectores. Viaja con cada captura para la procedencia.
    public static let version = "x-dom-2"

    /// Nombres de los manejadores del puente JS→Swift.
    public static let mensajeCaptura = "bridaXCaptura"
    public static let mensajeError = "bridaXError"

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
            "articulo": #"article[data-testid="tweet"]"#,
            "texto": #"[data-testid="tweetText"]"#,
            "autor": #"[data-testid="User-Name"] a[href]"#,
            "enlacePublicacion": #"a[href*="/status/"]"#,
            "acciones": #"[role="group"]"#,
            "fecha": "time[datetime]",
            "fotos": #"[data-testid="tweetPhoto"] img"#,
            "videos": #"[data-testid="videoPlayer"] video[poster]"#,
            "enlaces": "a[href]",
            "acortador": "t.co",
            // Estado de la sesión: cuenta visible arriba y botón de acceso en la página pública.
            "cuentaConectada": #"[data-testid="SideNav_AccountSwitcher_Button"]"#,
            "entrar": #"[data-testid="loginButton"], a[href="/login"], a[href="/i/flow/login"]"#,
            "rutasSinSesion": ["/login", "/i/flow/login"],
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
          window.__bridaX = true;
          const MARCA = "data-brida-x";
          const MAX_RESPUESTAS = 24;
          const MAX_ENLACES = 40;
          const MAX_MEDIOS = 8;
          const RE_PERMALINK = /^\/([A-Za-z0-9_]{1,15})\/status\/[0-9]{1,25}/;
          const RE_PAGINA_PUBLICACION = /^\/[A-Za-z0-9_]{1,15}\/status\/[0-9]{1,25}/;
          const RE_USUARIO = /^\/([A-Za-z0-9_]{1,15})\/?$/;

          function enviar(nombre, cuerpo) {
            try { window.webkit.messageHandlers[nombre].postMessage(cuerpo); } catch (error) { }
          }

          function permalink(articulo) {
            for (const enlace of articulo.querySelectorAll(S.enlacePublicacion)) {
              const ruta = new URL(enlace.href, baseLogica).pathname;
              const m = RE_PERMALINK.exec(ruta);
              if (m) { return "https://x.com" + m[0]; }
            }
            return null;
          }

          function usuarioDelAutor(articulo) {
            const enlace = articulo.querySelector(S.autor);
            if (!enlace) { return ""; }
            const m = RE_USUARIO.exec(new URL(enlace.href, baseLogica).pathname);
            return m ? m[1] : "";
          }

          // X acorta cada enlace, pero escribe la dirección entera dentro de él, con el principio y el final
          // ocultos a la vista. Con eso se sabe adónde va sin visitarlo.
          function destino(enlace) {
            if (enlace.hostname !== S.acortador) { return enlace.href; }
            const escrito = enlace.textContent.trim().replace(/…$/, "");
            return /^https?:\/\/[^\s…]+$/.test(escrito) ? escrito : enlace.href;
          }

          function leer(articulo) {
            const url = permalink(articulo);
            if (!url) { return null; }
            const texto = articulo.querySelector(S.texto);
            const fecha = articulo.querySelector(S.fecha);
            const medios = Array.from(articulo.querySelectorAll(S.fotos))
              .map(function (imagen) { return imagen.src; })
              .concat(Array.from(articulo.querySelectorAll(S.videos)).map(function (video) { return video.poster; }))
              .filter(function (src) { return src.indexOf("https://") === 0; })
              .slice(0, MAX_MEDIOS);
            const enlaces = Array.from(new Set(
              Array.from(articulo.querySelectorAll(S.enlaces))
                .map(destino)
                .filter(function (href) { return /^https?:\/\//.test(href); })
            )).slice(0, MAX_ENLACES);
            return {
              url: url,
              usuario: usuarioDelAutor(articulo),
              texto: texto ? texto.innerText : "",
              fecha: fecha ? fecha.getAttribute("datetime") : null,
              medios: medios,
              enlaces: enlaces
            };
          }

          function inyectar() {
            for (const articulo of document.querySelectorAll(S.articulo)) {
              if (articulo.querySelector("[" + MARCA + "]")) { continue; }
              const acciones = articulo.querySelector(S.acciones);
              if (!acciones) { continue; }
              const boton = document.createElement("button");
              boton.type = "button";
              boton.setAttribute(MARCA, S.version);
              boton.setAttribute("aria-label", S.etiquetaBoton);
              boton.textContent = S.etiquetaBoton;
              acciones.appendChild(boton);
            }
          }

          let pendiente = 0;
          new MutationObserver(function () {
            clearTimeout(pendiente);
            pendiente = setTimeout(inyectar, 200);
          }).observe(document.body || document.documentElement, { childList: true, subtree: true });
          inyectar();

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
              const articulos = Array.from(document.querySelectorAll(S.articulo));
              const actual = boton.closest(S.articulo);
              const indice = articulos.indexOf(actual);
              const principal = actual ? leer(actual) : null;
              const publicaciones = principal ? [principal] : [];
              // La conversación existe en la página de una publicación. En el inicio o en un perfil,
              // dos publicaciones seguidas del mismo autor son dos publicaciones, no un hilo.
              if (principal && RE_PAGINA_PUBLICACION.test(rutaPagina)) {
                for (let i = indice + 1; i < articulos.length && publicaciones.length <= MAX_RESPUESTAS; i++) {
                  const siguiente = leer(articulos[i]);
                  if (!siguiente || siguiente.usuario !== principal.usuario) { break; }
                  publicaciones.push(siguiente);
                }
              }
              enviar(S.mensajeCaptura, {
                version: S.version,
                paginaOrigen: location.href,
                diagnostico: {
                  articulos: articulos.length,
                  conPermalink: articulos.filter(function (a) { return permalink(a) !== null; }).length
                },
                publicaciones: publicaciones
              });
            } catch (error) {
              enviar(S.mensajeError, String(error && error.message ? error.message : error).slice(0, 120));
            }
          }, true);
        })();
        """#
    }
}
