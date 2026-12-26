//
//  VistaLoteInventario.swift — barra de selección, progreso, resultado y confirmación del lote
//
//  La barra cuenta la selección completa y las filas que el filtro oculta. La
//  hoja enseña cada elemento con su efecto o su bloqueo antes de pedir el clic.
//  El progreso y el resultado quedan a la vista junto a la lista: un fallo no
//  borra los éxitos ni los modelos que no estaban seleccionados.
//

import GestorModelosCore
import SwiftUI

// MARK: - Barra de selección

struct BarraSeleccionInventario: View {
    let seleccionados: Int
    let ocultos: Int
    let ocupado: Bool
    let alEjecutar: (OperacionLote) -> Void
    let alLimpiar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                Text(textoCuenta)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.texto).monospacedDigit()
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.001"), action: alLimpiar)
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                    .disabled(ocupado)
            }
            ScrollView(.horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    botonOperacion(.cargar)
                    botonOperacion(.descargar)
                    botonOperacion(.mover)
                    botonOperacion(.respaldar)
                    botonOperacion(.papelera)
                    MenuAccionesBrida(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.002"), acciones: [
                        AccionMenuBrida(titulo: OperacionLote.favoritoAñadir.titulo) { alEjecutar(.favoritoAñadir) },
                        AccionMenuBrida(titulo: OperacionLote.favoritoQuitar.titulo) { alEjecutar(.favoritoQuitar) },
                    ])
                    .disabled(ocupado)
                }
            }
            .barrasBrida()
        }
        .padding(Estilo.espacioControl)
        .overlay(alignment: .top) { Rectangle().fill(Estilo.linea).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.003", [String(describing: (textoCuenta))]))
    }

    private var textoCuenta: String { Self.texto(seleccionados: seleccionados, ocultos: ocultos) }

    /// «1 seleccionado», «2 seleccionados»: la forma verbal concuerda con la cuenta.
    static func texto(seleccionados: Int, ocultos: Int) -> String {
        let base = TextosZona02b.cantidad(seleccionados, uno: "zona02b.inventariovistaloteinventarioswi.043", varios: "zona02b.inventariovistaloteinventarioswi.044")
        return ocultos > 0 ? TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.004", [String(describing: (base)), String(describing: (FormatoNumeros.entero(ocultos)))]) : base
    }

    private func botonOperacion(_ operacion: OperacionLote) -> some View {
        Button(operacion.titulo) { alEjecutar(operacion) }
            .buttonStyle(operacion.destructiva ? EstiloBotonBrida(tipo: .destructivo, alto: 28)
                         : EstiloBotonBrida(tipo: .secundario, alto: 28))
            .fixedSize()
            .disabled(ocupado)
            .accessibilityLabel(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.053", [
                operacion.titulo,
                TextosZona02b.cantidad(seleccionados, uno: "zona02b.inventariovistaloteinventarioswi.043", varios: "zona02b.inventariovistaloteinventarioswi.044")]))
    }
}

// MARK: - Progreso y resultado por elemento

struct ProgresoLoteVista: View {
    let lote: LoteInventario

    var body: some View {
        switch lote.fase {
        case let .preparando(operacion):
            Text(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.005", [String(describing: (operacion.titulo.lowercased()))]))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        case let .ejecutando(operacion):
            ejecucion(operacion)
        case let .terminado(operacion):
            resultado(operacion)
        case .inactivo, .lista:
            EmptyView()
        }
    }

    private func ejecucion(_ operacion: OperacionLote) -> some View {
        let total = lote.resultados.count
        let hechos = total - lote.recuento.pendientes
        let fraccion = total == 0 ? 0 : Double(hechos) / Double(total)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                InsigniaBrida(operacion.titulo, tono: .trabajando)
                Text(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.039", [String(hechos), String(total)])).font(Estilo.mono(12)).monospacedDigit()
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.006")) { Task { await lote.cancelar() } }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                    .disabled(lote.cancelacionPedida)
            }
            BarraCapacidad(fraccion: fraccion, tinte: Estilo.acento, altura: 4)
            Text(lote.cancelacionPedida
                 ? TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.007")
                 : (lote.elementoActual.map { TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.008", [String(describing: ($0.nombre))]) } ?? TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.009")))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.010", [String(describing: (operacion.titulo)), String(describing: (hechos)), String(describing: (total))]))
    }

    private func resultado(_ operacion: OperacionLote) -> some View {
        let recuento = lote.recuento
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(operacion.titulo).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                Text(resumen(recuento)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.011")) { lote.descartar() }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                    .accessibilityLabel(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.012", [String(describing: (operacion.titulo))]))
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lote.resultados) { resultado in
                    filaResultado(resultado)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func filaResultado(_ resultado: ResultadoElementoLote) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            Text(resultado.elemento.nombre)
                .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            InsigniaBrida(Self.etiqueta(resultado.estado), tono: Self.tono(resultado.estado))
                .fixedSize()
            Text(resultado.detalle)
                .font(Estilo.ayuda)
                .foregroundStyle(resultado.estado == .fallido ? Estilo.estadoError : Estilo.textoSecundario)
                .lineLimit(2)
                .frame(maxWidth: 320, alignment: .leading)
        }
        .padding(.vertical, Estilo.espacioMicro)
        .overlay(alignment: .bottom) { Rectangle().fill(Estilo.linea).frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.013", [String(describing: (resultado.elemento.nombre)), String(describing: (Self.etiqueta(resultado.estado))), String(describing: (resultado.detalle))]))
    }

    private func resumen(_ recuento: RecuentoLote) -> String {
        [
            TextosZona02b.cantidad(recuento.correctos, uno: "zona02b.inventariovistaloteinventarioswi.045", varios: "zona02b.inventariovistaloteinventarioswi.046"),
            recuento.fallidos > 0 ? TextosZona02b.cantidad(recuento.fallidos, uno: "zona02b.inventariovistaloteinventarioswi.047", varios: "zona02b.inventariovistaloteinventarioswi.048") : nil,
            recuento.omitidos > 0 ? TextosZona02b.cantidad(recuento.omitidos, uno: "zona02b.inventariovistaloteinventarioswi.040", varios: "zona02b.inventariovistaloteinventarioswi.041") : nil,
            recuento.canceladas > 0 ? TextosZona02b.cantidad(recuento.canceladas, uno: "zona02b.inventariovistaloteinventarioswi.049", varios: "zona02b.inventariovistaloteinventarioswi.050") : nil,
            recuento.sinEfecto > 0 ? FormatoNumeros.plural(recuento.sinEfecto, TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.014"), TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.014")) : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    static func etiqueta(_ estado: EstadoElementoLote) -> String {
        switch estado {
        case .pendiente: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.015")
        case .enCurso: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.016")
        case .correcto: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.017")
        case .fallido: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.018")
        case .omitido: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.019")
        case .cancelado: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.020")
        case .sinEfecto: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.021")
        }
    }

    static func tono(_ estado: EstadoElementoLote) -> InsigniaBrida.Tono {
        switch estado {
        case .correcto: .activo
        case .fallido: .error
        case .enCurso: .trabajando
        case .pendiente, .omitido, .cancelado, .sinEfecto: .desconocido
        }
    }
}

// MARK: - Hoja de confirmación

/// Lista cada elemento con su efecto o su bloqueo. Un solo clic confirma el lote; las
/// marcas de confirmación se crean aquí, por elemento, con la huella que se muestra.
struct HojaLoteInventario: View {
    let lote: LoteInventario
    let operacion: OperacionLote
    @Environment(\.cerrarBrida) private var cerrar

    private var ejecutables: [PreparacionLote] { lote.ejecutables }
    private var omitidos: Int { lote.preparaciones.count - ejecutables.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(resumen)
                .font(Estilo.mono(14)).foregroundStyle(Estilo.texto)
                .monospacedDigit()
            Text(nota)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            ReglaBrida()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lote.preparaciones, id: \.elemento.id) { preparacion in
                        fila(preparacion)
                    }
                }
            }
            .barrasEnMargenBrida()
            .frame(maxHeight: 320)
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.006")) {
                    lote.cerrarPreparacion()
                    cerrar()
                }
                .keyboardShortcut(.cancelAction)
                Button(textoConfirmar) {
                    // El paso a ejecución es síncrono: cerrar la hoja después ya
                    // no puede cancelar la preparación (carrera del cierre).
                    lote.iniciarConfirmacion(marcas: marcas)
                    cerrar()
                }
                .buttonStyle(EstiloBotonBrida(tipo: operacion.destructiva ? .destructivo : .primario))
                .retornoConfirma(salvoSi: operacion.destructiva)
                .disabled(ejecutables.isEmpty)
            }
        }
        .padding(Estilo.espacioSeccion)
        .frame(width: 560, alignment: .leading)
    }

    private var resumen: String {
        let total = lote.preparaciones.count
        let aplicables = TextosZona02b.cantidad(ejecutables.count, uno: "zona02b.inventariovistaloteinventarioswi.051", varios: "zona02b.inventariovistaloteinventarioswi.052")
        return omitidos == 0
            ? TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.022", [String(describing: (operacion.titulo)), String(describing: (aplicables)), String(describing: (total))])
            : TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.023",
                                  [String(describing: (operacion.titulo)), String(describing: (aplicables)),
                                   String(describing: (total)),
                                   TextosZona02b.cantidad(omitidos,
                                                          uno: "zona02b.inventariovistaloteinventarioswi.040",
                                                          varios: "zona02b.inventariovistaloteinventarioswi.041")])
    }

    private var nota: String {
        if operacion.destructiva {
            return TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.042")
        }
        if operacion.firmada {
            return TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.025")
        }
        return TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.026")
    }

    private var textoConfirmar: String {
        ejecutables.isEmpty ? TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.027") : TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.028", [String(describing: (ejecutables.count))])
    }

    /// Una marca por elemento firmable. Solo la crea el clic de «Confirmar».
    private var marcas: [String: ConfirmacionHumana] {
        var resultado: [String: ConfirmacionHumana] = [:]
        for preparacion in ejecutables {
            guard let accion = preparacion.accionFirmable, let huella = preparacion.huella else { continue }
            resultado[preparacion.elemento.id] = ConfirmacionHumana.trasClicExplicito(accion: accion, huella: huella)
        }
        return resultado
    }

    private func fila(_ preparacion: PreparacionLote) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 2) {
                Text(preparacion.elemento.nombre)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.tail)
                // La nota de la hoja promete la huella: se enseña la que se firma.
                if let huella = preparacion.huella, !huella.isEmpty {
                    Text(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.029", [String(describing: (String(huella.prefix(10))))]))
                        .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                        .tooltipBrida(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.030", [String(describing: (huella))]))
                }
                // Efectos previstos: cargar o parar puede apagar otro modelo.
                ForEach(preparacion.efectos, id: \.self) { efecto in
                    Text(efecto)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(preparacion.bloqueo ?? preparacion.detalle)
                .font(Estilo.ayuda)
                .foregroundStyle(preparacion.bloqueo == nil ? Estilo.textoCuerpo : Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300, alignment: .leading)
        }
        .padding(.vertical, Estilo.espacioMicro)
        .overlay(alignment: .bottom) { Rectangle().fill(Estilo.linea).frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preparacion.bloqueo.map { TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.031", [String(describing: (preparacion.elemento.nombre)), String(describing: ($0))]) }
            ?? "\(preparacion.elemento.nombre): \(preparacion.detalle)")
    }
}

// MARK: - Filtros facetados

/// Grupos de filtros del Inventario. Cada opción muestra cuántas filas la tienen.
struct FiltrosFacetadosInventario: View {
    @Binding var facetas: FacetasInventario
    let recuentos: [ValorFaceta: Int]

    /// Título visible de un valor de faceta; lo usan los grupos y los chips de filtros activos.
    static func titulo(de valor: ValorFaceta) -> String {
        switch valor {
        case let .modalidad(clave): ModalidadBrida.desdeClave(clave)?.titulo ?? TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.032")
        case let .motor(clave): clave.isEmpty ? TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.033") : (PresentacionEvento.motorPresentado(clave) ?? clave)
        case let .estado(estado): estado.titulo
        case let .tamano(tamano): tamano.titulo
        case let .origen(origen): origen.titulo
        }
    }

    /// Nombre de la faceta a la que pertenece un valor, para desambiguar el chip.
    static func nombreFaceta(de valor: ValorFaceta) -> String {
        switch valor {
        case .modalidad: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.034")
        case .motor: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.035")
        case .estado: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.036")
        case .tamano: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.037")
        case .origen: TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.038")
        }
    }

    /// Títulos que varias facetas comparten: «Sin dato» es Tamaño y Origen. Un
    /// chip con uno de estos títulos nombra su faceta («Origen: Sin dato»).
    static let titulosRepetidos: Set<String> = {
        var vistos: [String: Int] = [:]
        let valores = ModalidadBrida.allCases.map { ValorFaceta.modalidad($0.rawValue) }
            + [ValorFaceta.motor("")]
            + EstadoFacetaInventario.allCases.map { ValorFaceta.estado($0) }
            + TamanoFacetaInventario.allCases.map { ValorFaceta.tamano($0) }
            + OrigenFacetaInventario.allCases.map { ValorFaceta.origen($0) }
        for valor in valores { vistos[titulo(de: valor), default: 0] += 1 }
        return Set(vistos.filter { $0.value > 1 }.keys)
    }()

    /// Título del chip de un filtro activo, con su faceta cuando el título se repite.
    static func tituloChip(de valor: ValorFaceta) -> String {
        let titulo = titulo(de: valor)
        guard titulosRepetidos.contains(titulo) else { return titulo }
        return "\(nombreFaceta(de: valor)): \(titulo)"
    }

    var body: some View {
        // Cinco grupos no caben en el popover: el scroll deja llegar a los últimos
        // (el popover mide su contenido con `fixedSize`; el tope acota la altura).
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                grupo(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.034"), valores: ModalidadBrida.allCases.map { ValorFaceta.modalidad($0.rawValue) })
                grupo(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.035"), valores: motores)
                grupo(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.036"), valores: EstadoFacetaInventario.allCases.map { ValorFaceta.estado($0) })
                grupo(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.037"), valores: TamanoFacetaInventario.allCases.map { ValorFaceta.tamano($0) })
                grupo(TextosZona02b.texto("zona02b.inventariovistaloteinventarioswi.038"), valores: OrigenFacetaInventario.allCases.map { ValorFaceta.origen($0) })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .barrasEnMargenBrida()
        // Con seis motores y cinco grupos el contenido ronda 440 pt: 460 deja
        // visibles las opciones de Origen y, con más datos, el ScrollView sigue.
        .frame(maxHeight: 460)
    }

    /// Motores con al menos una fila o ya elegidos, en orden alfabético presentable.
    private var motores: [ValorFaceta] {
        let presentes = recuentos.keys.compactMap { valor -> ValorFaceta? in
            if case .motor = valor { valor } else { nil }
        }
        let elegidos = facetas.valores.filter { if case .motor = $0 { true } else { false } }
        return Array(Set(presentes).union(elegidos))
            .sorted { claveDe($0).localizedCompare(claveDe($1)) == .orderedAscending }
    }

    @ViewBuilder
    private func grupo(_ titulo: String, valores: [ValorFaceta]) -> some View {
        let visibles = valores.filter { (recuentos[$0] ?? 0) > 0 || facetas.elegido($0) }
        if !visibles.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBrida(titulo)
                    .padding(.bottom, Estilo.espacioMicro)
                ForEach(visibles, id: \.self) { valor in
                    FiltroOpcionBrida(titulo: Self.titulo(de: valor), recuento: recuentos[valor] ?? 0,
                                      elegida: facetas.elegido(valor)) {
                        facetas.alternar(valor)
                    }
                }
            }
        }
    }

    private func claveDe(_ valor: ValorFaceta) -> String {
        switch valor {
        case let .modalidad(clave), let .motor(clave): clave
        default: ""
        }
    }
}
