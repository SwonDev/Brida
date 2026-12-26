//
//  VistaFichaCatalogo.swift — ficha del modelo en el inspector
//
//  Sin imágenes ni vista previa de Civitai. El model card se sanea y se lee
//  como texto; los datos van en pares clave–valor con reglas de 1 pt y los
//  identificadores internos, plegados en «Procedencia».
//

import GestorModelosCore
import SwiftUI

struct VistaFichaCatalogo: View {
    let proveedor: ProveedorCatalogo
    let cerrar: () -> Void
    var itemFijado: ItemCatalogo? = nil
    @Environment(\.fichaEnVentana) private var enVentana
    @Environment(AlmacenExplorador.self) private var almacen
    @Environment(AlmacenApp.self) private var app
    @Environment(ComparadorModelosAlmacen.self) private var comparador

    private var ficha: EstadoFicha { almacen.ficha }
    private var itemEfectivo: ItemCatalogo? { itemFijado ?? ficha.item }
    private var faseEfectiva: FaseExplorador { itemFijado != nil ? .listo : ficha.fase }
    private var idFicha: IdFichaModelo? {
        guard let itemEfectivo else { return nil }
        return IdFichaModelo(origen: proveedor == .hf ? .hf : .civitai,
                             id: IdFichaModelo.clave(itemEfectivo.id),
                             referencia: itemEfectivo.id, titulo: itemEfectivo.nombre)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                cabecera
                contenido
                VistaPlanCatalogo(plan: almacen.plan, modalidadClave: itemEfectivo?.modalidad,
                                  cerrar: cerrar, tituloLegible: itemEfectivo?.nombre)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Estilo.espacioMargen)
        }
        .barrasBrida()
        .scrollEdgeEffectHidden(true, for: .all)
        .background(enVentana ? Color.clear : Estilo.superficie)
    }

    @ViewBuilder
    private var cabecera: some View {
        if !enVentana {
            HStack {
                Spacer(minLength: 0)
                Button(action: cerrar) { IconoPixel(.cerrar) }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02d.t("ficha-catalogo.cerrar"))
                    .accessibilityLabel(TextosZona02d.t("ficha-catalogo.cerrar"))
            }
        }
        if let item = itemEfectivo {
            CabeceraFicha(id: item.id, nombre: item.nombre ?? item.id) {
                ConteoBrida(PresentacionModalidad.titulo(item.modalidad))
            } resumen: {
                ResumenEncajeFicha(item: item, proveedor: proveedor)
            } acciones: {
                botonPlan
                botonComparar(item: item)
                if let idFicha { BotonAbrirEnVentana(id: idFicha) }
            }
        } else {
            Text(TextosZona02d.t("ficha-catalogo.titulo")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch faseEfectiva {
        case .inicial:
            Text(TextosZona02d.t("ficha-catalogo.elige"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
        case .cargando:
            EstadoCargando(seccion: TextosZona02d.t("ficha-catalogo.cargando"))
        case .vacio:
            Text(TextosZona02d.t("ficha-catalogo.sin-ficha"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
        case let .requiereCuenta(mensaje), let .noDisponible(mensaje), let .error(mensaje):
            EstadoSinDatos(titulo: TextosZona02d.t("ficha-catalogo.leer-error"), causa: mensaje, esError: true,
                           accion: TextosZona02d.t("comun.reintentar"), bloqueo: .buscarEnLinea,
                           refrescar: reintentarFicha)
        case let .limite(segundos):
            aviso(TextosZona02d.t("ficha-catalogo.limite", segundos.map { TextosZona02d.t("ficha-catalogo.espera-segundos", "\($0)") } ?? TextosZona02d.t("ficha-catalogo.reintentar-despues")),
                  error: false)
        case .listo, .cargandoMas:
            if let item = itemEfectivo { datos(item: item) }
        }
    }

    /// Vuelve a pedir la ficha del elemento abierto; sin elemento no hay acción.
    private var reintentarFicha: (() -> Void)? {
        guard let item = itemEfectivo else { return nil }
        return { Task { await almacen.abrirFicha(proveedor: proveedor, item: item) } }
    }

    private func aviso(_ texto: String, error: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(error ? .error : .aviso)
                .foregroundStyle(error ? Estilo.estadoError : Estilo.estadoTrabajando)
                .accessibilityHidden(true)
            Text(texto).font(Estilo.cuerpo)
                .foregroundStyle(error ? Estilo.estadoError : Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func datos(item: ItemCatalogo) -> some View {
        ResumenRecomendacionFicha(
            repo: proveedor == .hf ? item.id : nil,
            formatos: item.formatos, cuantizaciones: item.cuantizaciones,
            candidatos: app.recomendados.cache.valor?.candidatos ?? [],
            errorCache: ResolucionFichaRecomendacion.errorCache(app.recomendados.cache.fase),
            cacheCargando: app.recomendados.cacheEnCarga,
            cabeAhora: item.cabeAhora, compatibilidadMotivo: item.motivoEncajeVisible)
        SeccionDatos(item: item, proveedor: proveedor)
        FichaArtefactoVista(item: item, proveedor: proveedor)
        VistaArchivos(item: item)
        VistaCard(markdown: item.modelCardMarkdown)
        if let enlace = PresentacionCatalogo.enlace(item, proveedor: proveedor) {
            Link(destination: enlace) {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.abrirFuera)
                    Text(TextosZona02d.t("ficha-catalogo.abrir-en", "\(proveedor.titulo)"))
                }
                .font(Estilo.ayuda)
            }
            .accessibilityLabel(TextosZona02d.t("ficha-catalogo.abrir-externa-en", "\(proveedor.titulo)"))
        }
    }

    private var botonPlan: some View {
        Button {
            guard let item = itemEfectivo else { return }
            Task { await almacen.planificar(proveedor: proveedor, item: item) }
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.planificarDescarga)
                Text(TextosZona02d.t("ficha-catalogo.planificar"))
            }
        }
        .buttonStyle(.bridaPrimario)
        .accessibilityLabel(TextosZona02d.t("ficha-catalogo.planificar-accesible"))
        .deshabilitadaPorCondicion(.descargar, ayuda: TextosZona02d.t("ficha-catalogo.planificar-ayuda"))
    }

    private func botonComparar(item: ItemCatalogo) -> some View {
        Button(TextosZona02d.t("ficha-catalogo.comparar")) {
            comparador.añadir(ComparadorDatos.desdeItem(
                item, proveedor: proveedor, ramTotalGib: app.inicio.valor?.ramTotalGib,
                guardia: app.asistente.guardia))
        }
        .buttonStyle(.bridaSecundario)
        .accessibilityLabel(TextosZona02d.t("ficha-catalogo.comparar-accesible", "\(item.nombre ?? item.id)"))
    }
}

private struct SeccionDatos: View {
    let item: ItemCatalogo
    let proveedor: ProveedorCatalogo

    private let ancho: CGFloat = 104

    private var cuantizaciones: some View {
        let publicadas = PresentacionMetadatosFicha.cuantizaciones(item.cuantizaciones)
        return VStack(alignment: .leading, spacing: 2) {
            FilaClaveValor(TextosZona02d.t("comun.cuantizacion"), publicadas.resumen, anchoClave: ancho)
            if publicadas.todas.isEmpty {
                Text(TextosZona02d.t("ficha-catalogo.sin-cuantizaciones"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            } else if publicadas.ocultas > 0 {
                DesplegableBrida(TextosZona02d.t(
                    publicadas.ocultas == 1 ? "ficha-catalogo.ver-restantes-uno" : "ficha-catalogo.ver-restantes-otros",
                    TextosZona02d.cantidad(publicadas.ocultas, uno: "ficha-catalogo.cuantizacion-uno", varios: "ficha-catalogo.cuantizacion-otros"))) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(publicadas.todas, id: \.self) { valor in
                            Text(valor).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                                .seleccionBrida()
                        }
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            FilaClaveValor(TextosZona02d.t("x.ficha.tamano"), PresentacionCatalogo.tamano(item.bytesTotal), anchoClave: ancho)
            FilaClaveValor(TextosZona02d.t("voz.formato"), item.formatos.isEmpty ? TextosZona02d.t("comun.sin-dato") : item.formatos.joined(separator: ", "),
                           anchoClave: ancho)
            cuantizaciones
            if let arquitectura = item.ggufArchitecture {
                FilaClaveValor(TextosZona02d.t("semantica.arquitectura"), arquitectura, anchoClave: ancho)
            }
            if let contexto = item.ggufContextLength {
                FilaClaveValor(TextosZona02d.t("capacidad.contexto"), FormatoNumeros.contexto(contexto), anchoClave: ancho)
            }
            FilaClaveValor(TextosZona02d.t("ficha-catalogo.descargas"), PresentacionCatalogo.numero(item.descargas), anchoClave: ancho)
            FilaClaveValor(TextosZona02d.t("ficha-catalogo.actualizado"), PresentacionCatalogo.fecha(item.actualizado), anchoClave: ancho)
            if let aviso = PresentacionCatalogo.avisoLicenciaH3(item, proveedor: proveedor) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(aviso)
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                    if let destino = PresentacionCatalogo.enlaceLicenciaH3 {
                        Link(TextosZona02d.t("ficha-catalogo.licencia-h3"), destination: destino)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.acento)
                            .accessibilityLabel(TextosZona02d.t("ficha-catalogo.licencia-h3-accesible"))
                    }
                    Text(TextosZona02d.t("ficha-catalogo.licencia-resumen"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let aviso = PresentacionCatalogo.avisoLicenciaModelo(item, proveedor: proveedor) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(aviso)
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                    if let destino = PresentacionCatalogo.enlaceLicenciaModelo(item, proveedor: proveedor) {
                        Link(TextosZona02d.t("ficha-catalogo.licencia-original"), destination: destino)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.acento)
                            .accessibilityLabel(TextosZona02d.t("ficha-catalogo.licencia-original-accesible"))
                    }
                    Text(TextosZona02d.t("ficha-catalogo.licencia-resumen"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let gating = PresentacionCatalogo.gating(item) {
                FilaClaveValor(TextosZona02d.t("ficha-catalogo.acceso"), gating, anchoClave: ancho)
            }
            if proveedor == .civitai, !item.baseModels.isEmpty {
                FilaClaveValor(TextosZona02d.t("ficha-catalogo.modelo-base"), Array(Set(item.baseModels)).sorted().prefix(4).joined(separator: ", "),
                               anchoClave: ancho)
            }
            ReglaBrida()
            DesplegableBrida(TextosZona02d.t("harness.procedencia")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FilaClaveValor(TextosZona02d.t("ficha-catalogo.id"), item.id, anchoClave: ancho)
                    if let revision = item.revision {
                        FilaClaveValor(TextosZona02d.t("comun.revision"), String(revision.prefix(12)), anchoClave: ancho)
                    }
                    if let fuente = item.compatibilidadFuente, !fuente.isEmpty {
                        FilaClaveValor(TextosZona02d.t("ficha-catalogo.compatibilidad"), fuente, anchoClave: ancho)
                    }
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("ficha-catalogo.datos-accesible"))
    }
}
