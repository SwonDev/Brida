//
//  VistaMotores+Novedades.swift — descubrimiento de motores
//
//  `motores-descubrir` es solo observación: abrir un enlace exige clic y «Ver
//  propuesta de instalación» entra en el recorrido `motor instalar` existente,
//  que vuelve a revisar fuente y estado. Esta vista no instala nada ni sondea
//  en reposo; lo que el backend integra solo se muestra y se retira en su
//  panel.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaNovedadesMotores: View {
    /// Motores que la app ya conoce, con sus alias `motores`: solo sobre ellos
    /// se ofrece la propuesta de `motor instalar`, siempre con el id canónico.
    let motoresCatalogo: [MotorCatalogo]
    let abrirPropuesta: (String) -> Void
    /// Vigilancia `autopiloto`: abre el plan efímero del Autopiloto, nunca
    /// descarga.
    var planificar: (ObjetivoAutopiloto) -> Void = { _ in }

    @State private var almacen = AlmacenNovedadesMotores()

    private var categorias: [(String, String)] {
        [("", TextosZona02d.t("x.filtro.todas"))] + AlmacenNovedadesMotores.categorias.map { clave in
            let cuenta = almacen.cuentasPorCategoria[clave] ?? 0
            return (clave, TextosZona02d.t("modalidad.texto", "\(AlmacenNovedadesMotores.etiquetaCategoria(clave))", "\(cuenta)"))
        }
    }

    /// El límite horario solo bloquea mientras la marca esté en el futuro:
    /// una marca vencida (caché del día anterior) no deja «Actualizar» inerte.
    static func actualizacionBloqueada(_ proximo: String?, ahora: Date = Date()) -> Bool {
        guard let proximo, let fecha = FormatoNumeros.parsearFecha(proximo) else { return false }
        return fecha > ahora
    }

    private var actualizacionBloqueada: Bool {
        Self.actualizacionBloqueada(almacen.proximoPermitido)
    }

    var body: some View {
        ContenedorSeccion {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioControl) {
                    MenuBrida(TextosZona02d.t("piezas.categoria"), opciones: categorias, seleccion: $almacen.categoria)
                    Button {
                        Task { await almacen.cargar() }
                    } label: {
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(.masResultados)
                            Text(TextosZona02d.t("comun.actualizar"))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(actualizacionBloqueada)
                    .tooltipBrida(actualizacionBloqueada
                                  ? almacen.proximoPermitido.map { TextosZona02d.t("motores.novedades.proximo-permitido", "\($0)") }
                                  : TextosZona02d.t("motores.novedades.tooltip-actualizar"))
                }
                if let aviso = almacen.avisoTexto {
                    avisoLinea(aviso, esError: false)
                }
                if actualizacionBloqueada, let proximo = almacen.proximoPermitido {
                    Text(TextosZona02d.t("motores.novedades.podras-actualizar", "\(proximo)"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                if ArgumentosCaptura.novedades() != nil || ArgumentosCaptura.autopiloto() == "vigilancia" {
                    Text(ArgumentosCaptura.etiquetaDatosDemostracion).font(Estilo.procedencia)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .accessibilityLabel(ArgumentosCaptura.etiquetaDatosDemostracion)
                } else if almacen.respuesta?.desdeCache == true {
                    Text(TextosZona02d.t("motores.novedades.datos-cache")).font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                }
            }
        } contenido: {
            PanelMotoresIntegrados()
            bloqueVigilancia
            contenido
        }
        .task {
            await almacen.cargar()
#if !BRIDA_SIN_CAPTURAS
            let semilla = ArgumentosCaptura.autopiloto() == "vigilancia"
                ? "vigilancia" : ArgumentosCaptura.novedades()
            SemillaCapturaNovedades.aplicar(semilla, en: almacen)
#endif
        }
    }

    private var bloqueVigilancia: some View {
        PanelBrida(titulo: TextosZona02d.t("motores.novedades.vigilancia-titulo"),
                   detalle: TextosZona02d.t("motores.novedades.vigilancia-detalle")) {
            ForEach(AlmacenNovedadesMotores.vigilancia(almacen.respuesta)) { entrada in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entrada.nombre).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        Text(entrada.motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if entrada.disponible {
                        Button(TextosZona02d.t("motores.novedades.planificar")) {
                            planificar(ObjetivoAutopiloto(tipo: "modelo", id: "hf:\(entrada.nombre)"))
                        }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02d.t("motores.novedades.preparar-plan", "\(entrada.nombre)"))
                    } else {
                        InsigniaBrida(TextosZona02d.t("motores.novedades.esperando-pesos"), tono: .neutro)
                    }
                }
                .accessibilityElement(children: .contain)
                ReglaBrida()
            }
            Text(TextosZona02d.t("motores.novedades.nota-descarga"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch almacen.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02d.t("motores.novedades.cargando-seccion"))
        case .error:
            EstadoSinDatos(titulo: TextosZona02d.t("motores.novedades.error"),
                           causa: almacen.errorTexto ?? TextosZona02d.t("motores.novedades.sin-causa"),
                           esError: true) {
                Task { await almacen.cargar() }
            }
        case .vacio:
            let causaVacio = ArgumentosCaptura.novedades() != nil
                || ArgumentosCaptura.autopiloto() == "vigilancia"
                ? TextosZona02d.t("motores.novedades.vacio-demo")
                : almacen.respuesta?.desdeCache == true
                ? TextosZona02d.t("motores.novedades.vacio-cache")
                : TextosZona02d.t("motores.novedades.vacio-sin-publicar")
            EstadoSinDatos(titulo: TextosZona02d.t("motores.novedades.vacio-titulo"),
                           causa: causaVacio,
                           esError: false) {
                Task { await almacen.cargar() }
            }
        case .listo, .aviso:
            if almacen.novedadesFiltradas.isEmpty {
                EstadoSinDatos(titulo: TextosZona02d.t("motores.novedades.vacio-categoria"),
                               causa: TextosZona02d.t("motores.novedades.vacio-categoria-causa"),
                               esError: false) {
                    almacen.categoria = ""
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Self.filas(almacen.novedadesFiltradas)) { fila in
                        FilaNovedad(
                            novedad: fila.novedad,
                            idGestionable: Self.idGestionable(fila.novedad, motores: motoresCatalogo),
                            abrirPropuesta: abrirPropuesta
                        )
                        ReglaBrida()
                    }
                }
            }
        }
    }

    private func avisoLinea(_ texto: String, esError: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(esError ? .error : .aviso)
                .foregroundStyle(esError ? Estilo.estadoError : Estilo.estadoTrabajando)
            Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Identidad estable: al cambiar de filtro no se reutilizan filas ajenas.
    private struct FilaIdentificable: Identifiable {
        let id: String
        let novedad: NovedadMotores
    }

    private static func filas(_ novedades: [NovedadMotores]) -> [FilaIdentificable] {
        novedades.map { novedad in
            FilaIdentificable(
                id: "\(novedad.nombre)|\(novedad.enlace ?? "")|\(novedad.fecha ?? "")|\(novedad.actualizado ?? "")",
                novedad: novedad)
        }
    }

    /// Solo HTTPS y host exacto de X. Un prefijo `http` aceptaría esquemas
    /// arbitrarios y un sufijo permitiría dominios suplantados.
    static func enlaceSeguro(_ texto: String?) -> URL? {
        guard let texto, let url = URL(string: texto),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "x.com" else { return nil }
        return url
    }

    /// La modalidad suele repetir la categoría en `motores-descubrir`: no la
    /// mostramos dos veces.
    static func modalidades(_ novedad: NovedadMotores) -> [String] {
        (novedad.modalidades ?? []).compactMap { modalidad in
            guard modalidad != novedad.categoria else { return nil }
            return AlmacenNovedadesMotores.etiquetaCategoria(modalidad)
        }
    }

    /// Devuelve el ID del catálogo que coincide exactamente, no un boolean: esa
    /// es la clave que se envía a la propuesta de `motor instalar`. Ni
    /// substrings ni tokens sueltos, que darían falsos positivos con IDs
    /// cortos.
    static func idGestionable(_ novedad: NovedadMotores, motores: [MotorCatalogo]) -> String? {
        // Además de estar en el catálogo, el backend tiene que poder instalarlo; si no, no se ofrece una
        // propuesta que `motor instalar` rechazaría (ACE-Step, YuE, etc.).
        let nombre = novedad.nombre.lowercased()
        if let exacto = motores.first(where: { $0.id.lowercased() == nombre && $0.instalable == true }) {
            return exacto.id
        }
        // Un alias antiguo resuelve al id canónico que publica hoy el backend.
        if let porAlias = motores.first(where: {
            $0.instalable == true && $0.aliasB23.map { $0.lowercased() }.contains(nombre)
        }) {
            return porAlias.id
        }
        return nil
    }
}

/// Fila de dos líneas: identidad y modalidades; resumen y cifras.
private struct FilaNovedad: View {
    let novedad: NovedadMotores
    let idGestionable: String?
    let abrirPropuesta: (String) -> Void

    private var actualizado: String {
        let fecha = FormatoNumeros.parsearFecha(novedad.actualizado ?? novedad.fecha)
        return fecha.map { TextosZona02d.t("motores.novedades.actualizado", "\(MarcaFrescura.antiguedad($0))") } ?? TextosZona02d.t("novedades-x.sin-fecha")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(novedad.nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                    .tooltipBrida(novedad.nombre)
                if let categoria = novedad.categoria {
                    ConteoBrida(AlmacenNovedadesMotores.etiquetaCategoria(categoria))
                }
                ForEach(VistaNovedadesMotores.modalidades(novedad), id: \.self) { modalidad in
                    ConteoBrida(modalidad)
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(novedad.resumen ?? TextosZona02d.t("motores.novedades.sin-resumen"))
                    .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).truncationMode(.tail)
                    .tooltipBrida(novedad.resumen ?? TextosZona02d.t("motores.novedades.sin-resumen"))
                if let estrellas = AlmacenNovedadesMotores.estrellas(novedad.estrellas) {
                    HStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.valoracion).foregroundStyle(Estilo.textoSecundario)
                        Text("\(estrellas)").font(Estilo.mono(11))
                            .foregroundStyle(Estilo.textoSecundario)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(TextosZona02d.t("motores.novedades.estrellas", "\(estrellas)"))
                }
                Text(actualizado).font(Estilo.mono(11))
                    .foregroundStyle(Estilo.textoSecundario)
                if novedad.yaGestionado == true {
                    InsigniaBrida(TextosZona02d.t("motores.novedades.ya-gestionado"), tono: .activo)
                }
                Spacer(minLength: 0)
                if let id = idGestionable {
                    Button {
                        abrirPropuesta(id)
                    } label: {
                        IconoPixel(.planificarDescarga).foregroundStyle(Estilo.textoEnfasis)
                    }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -3))
                    .frame(width: 22, height: 22)
                    .cajaBrida()
                    .tooltipBrida(TextosZona02d.t("motores.novedades.ver-propuesta"))
                    .accessibilityLabel(TextosZona02d.t("motores.novedades.ver-propuesta-de", "\(novedad.nombre)"))
                }
                if let url = VistaNovedadesMotores.enlaceSeguro(novedad.enlace) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        IconoPixel(.abrirFuera).foregroundStyle(Estilo.textoEnfasis)
                    }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -3))
                    .frame(width: 22, height: 22)
                    .cajaBrida()
                    .tooltipBrida(novedad.enlace)
                    .accessibilityLabel(TextosZona02d.t("motores.novedades.abrir-enlace", "\(novedad.nombre)"))
                }
            }
        }
        .padding(.vertical, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("piezas.texto", novedad.nombre,
                                            novedad.categoria ?? TextosZona02d.t("motores.novedades.sin-categoria"),
                                            actualizado))
    }
}
