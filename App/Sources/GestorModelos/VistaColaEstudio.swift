//
//  VistaColaEstudio.swift — lo que se está creando, lo que espera y lo que no ha salido
//
//  Una fila o veinte: la hoja mide lo que su lista, hasta el alto de la ventana. Arriba lo que está en marcha y, después, lo
//  que espera, en su orden. La vista solo presenta: guardar, firmar, reintentar y parar son operaciones del almacén.
//

import GestorModelosCore
import SwiftUI

struct VistaColaEstudio: View {
    @Bindable var almacen: AlmacenEstudio
    let cerrar: () -> Void

    @State private var porDescartar: SolicitudGeneracionEfimera?
    @State private var reencolando: UUID?
    @State private var errorAccion: String?
    @State private var altoLista: CGFloat?

    private var elementos: [ElementoColaEstudio] { almacen.colaEstudio.elementos }
    private var pendientes: [ElementoColaEstudio] { almacen.colaEstudio.pendientes }

    enum Grupo: String, CaseIterable, Identifiable {
        case enMarcha, esperando, sinSalir, hechas
        var id: String { rawValue }

        static func de(_ estado: EstadoElementoCola) -> Grupo {
            switch estado {
            case .enviando, .esperandoMotor, .enCurso, .cancelando: .enMarcha
            case .pendiente: .esperando
            case .fallido, .aplazado, .requiereRevision: .sinSalir
            case .completado, .cancelado: .hechas
            }
        }

        /// «3 esperando», «1 acabada».
        func cuenta(_ cuantas: Int) -> String {
            let (una, varias) = switch self {
            case .enMarcha: (TextosZona02c.t("cola.cuenta.en-marcha"), TextosZona02c.t("cola.cuenta.en-marcha"))
            case .esperando: (TextosZona02c.t("cola.cuenta.esperando"), TextosZona02c.t("cola.cuenta.esperando"))
            case .sinSalir: (TextosZona02c.t("cola.cuenta.sin-salir"), TextosZona02c.t("cola.cuenta.sin-salir"))
            case .hechas: (TextosZona02c.t("cola.cuenta.acabada"), TextosZona02c.t("cola.cuenta.acabadas"))
            }
            return FormatoNumeros.plural(cuantas, una, varias)
        }

        var titulo: String {
            switch self {
            case .enMarcha: TextosZona02c.t("cola.grupo.enMarcha")
            case .esperando: TextosZona02c.t("cola.grupo.esperando")
            case .sinSalir: TextosZona02c.t("cola.grupo.sinSalir")
            case .hechas: TextosZona02c.t("cola.grupo.hechas")
            }
        }
    }

    /// Las que esperan van en su orden, que es en el que se harán; las acabadas, lo último primero.
    static func grupos(_ elementos: [ElementoColaEstudio]) -> [(grupo: Grupo, filas: [ElementoColaEstudio])] {
        Grupo.allCases.compactMap { grupo in
            let suyas = elementos.filter { Grupo.de($0.estado) == grupo }
            guard !suyas.isEmpty else { return nil }
            return (grupo, grupo == .hechas || grupo == .sinSalir ? suyas.reversed() : suyas)
        }
    }

    /// Solo hay algo que contar con la cola leída y sin error de lectura.
    private var leida: Bool {
        almacen.colaEstudioCargada && almacen.avisoCargaColaEstudio == nil && almacen.errorColaEstudio?.isEmpty != false
    }

    private var resumen: String? {
        guard leida, !elementos.isEmpty else { return nil }
        return Self.grupos(elementos).map { $0.grupo.cuenta($0.filas.count) }
            .joined(separator: " · ")
    }

    private var enPausa: Bool { leida && almacen.colaEstudio.colaSuspendida && elementos.contains { !$0.estado.esTerminal } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cabecera
            if !almacen.colaEstudioCargada {
                EstadoCargando(seccion: TextosZona02c.t("cola.cargando"), forma: .listaFilas).padding(.top, Estilo.espacioTarjeta)
            } else if let aviso = almacen.avisoCargaColaEstudio {
                estadoError(descripcion(aviso), conCopia: true)
            } else if !leida {
                estadoError(ErrorLegible.legible(almacen.errorColaEstudio ?? TextosZona02c.t("cola.error-fallback")), conCopia: false)
            } else if elementos.isEmpty {
                vacia
            } else {
                if enPausa { avisoPausa }
                if let errorAccion { avisoError(errorAccion) }
                lista
            }
        }
        // De borde a borde de su hoja: el aire lo pone cada parte.
        .padding(-Estilo.espacioSeccion)
        .frame(minWidth: 460, idealWidth: 640, maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("cola.accesible"))
        .hojaBrida(item: $porDescartar, titulo: AccionGeneracionEfimera.descartar.titulo) { solicitud in
            ConfirmacionGeneracionEfimeraVista(solicitud: solicitud) { confirmacion in
                await gestionar(.descartar, jobId: solicitud.jobId, confirmacion: confirmacion)
                porDescartar = nil
            }
        }
    }

    private var cabecera: some View {
        HStack(alignment: .center, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TextosZona02c.t("cola.titulo")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                if let resumen {
                    Text(resumen).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("b4.estudio.cola.estado")
                }
            }
            Spacer(minLength: Estilo.espacioControl)
            if leida, !pendientes.isEmpty, !almacen.colaEstudio.colaSuspendida {
                Button(TextosZona02c.t("cola.pausar")) { almacen.suspenderColaEstudio() }.fixedSize()
            }
            if leida, elementos.contains(where: { Grupo.de($0.estado) == .hechas && !porGuardar($0) }) {
                Button(TextosZona02c.t("cola.quitar-hechas")) { quitarHechas() }.fixedSize()
                    .accessibilityIdentifier("b4.estudio.cola.quitar-hechas")
            }
            Button(TextosZona02c.t("comun.cerrar"), action: cerrar).fixedSize()
                .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.bridaSecundario)
        .padding(.horizontal, Estilo.espacioSeccion)
        .padding(.vertical, Estilo.espacioTarjeta)
        .overlay(alignment: .bottom) { ReglaBrida(color: Estilo.bordePanel) }
    }

    private var avisoPausa: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            IconoPixel(.pausa).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
            Text(TextosZona02c.t("cola.pausa-ayuda")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02c.t("cola.reanudar")) { Task { await almacen.reanudarColaEstudio() } }
                .buttonStyle(.bridaPrimario).fixedSize()
                .accessibilityIdentifier("b4.estudio.cola.reanudar")
        }
        .padding(.horizontal, Estilo.espacioSeccion)
        .padding(.vertical, Estilo.espacioGrupo)
        .background(Estilo.relleno)
        .overlay(alignment: .bottom) { ReglaBrida() }
        .accessibilityElement(children: .contain)
    }

    private func avisoError(_ texto: String) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
            Text(texto).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(TextosZona02c.t("comun.cerrar")) { errorAccion = nil }.buttonStyle(.bridaSecundario).fixedSize()
        }
        .padding(.horizontal, Estilo.espacioSeccion)
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityIdentifier("b4.estudio.cola.error-accion")
    }

    // MARK: - Lista

    private var lista: some View {
        let grupos = Self.grupos(elementos)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(grupos, id: \.grupo) { grupo in
                    // Con uno solo, el resumen de arriba ya lo dice.
                    if grupos.count > 1 {
                        EtiquetaBrida(grupo.grupo.titulo)
                            .padding(.horizontal, Estilo.espacioSeccion)
                            .padding(.top, Estilo.espacioTarjeta)
                            .padding(.bottom, Estilo.espacioMicro)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(Array(grupo.filas.enumerated()), id: \.element.id) { indice, elemento in
                        if indice > 0 { ReglaBrida().padding(.leading, Estilo.espacioSeccion + PlacaIconoBrida.lado + Estilo.espacioGrupo) }
                        fila(elemento)
                    }
                }
            }
            .padding(.vertical, Estilo.espacioControl)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { altoLista = $0 }
        }
        .barrasBrida()
        // Mide lo que su contenido; si no cabe en la ventana, encoge y se desplaza.
        .frame(minHeight: 0, idealHeight: altoLista ?? CGFloat(elementos.count) * 72, maxHeight: altoLista ?? .infinity)
        .accessibilityIdentifier("b4.estudio.cola.lista")
    }

    @ViewBuilder
    private func fila(_ elemento: ElementoColaEstudio) -> some View {
        let trabajo = almacen.resultadosColaEstudio[elemento.id]
        let puesto = pendientes.firstIndex { $0.id == elemento.id }
        let texto = resumen(elemento.contenido)
        let dibujo = HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            PlacaIconoBrida(icono: elemento.modalidad.modalidadEstudio.icono, familia: .crear)
                .tooltipBrida(nombre(elemento.modalidad))
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(texto.isEmpty ? nombre(elemento.modalidad) : texto)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                Text(estado(elemento, trabajo: trabajo)).font(Estilo.descripcion).foregroundStyle(color(elemento.estado))
                    .fixedSize(horizontal: false, vertical: true)
                if let trabajo, !trabajo.terminado, let espera = trabajo.espera {
                    BotonHacerSitio(cliente: almacen.cliente, jobId: trabajo.jobId, espera: espera)
                }
                if let trabajo, let fraccion = trabajo.fraccion, !trabajo.terminado {
                    BarraCapacidad(fraccion: fraccion, tinte: Estilo.acento, altura: 4, etiquetaAccesible: TextosZona02c.t("cola.progreso-accesible"))
                        .padding(.top, Estilo.espacioMicro)
                }
                if elemento.estado == .completado, let trabajo { resultado(trabajo, modalidad: elemento.modalidad) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            acciones(elemento, puesto: puesto, trabajo: trabajo)
        }
        .padding(.horizontal, Estilo.espacioSeccion)
        .padding(.vertical, Estilo.espacioGrupo)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("b4.estudio.cola.fila.\(elementos.firstIndex { $0.id == elemento.id } ?? 0)")
        if puesto != nil {
            dibujo
                .draggable(elemento.id.uuidString)
                .dropDestination(for: String.self) { ids, _ in soltar(ids, sobre: elemento) }
        } else {
            dibujo
        }
    }

    private func soltar(_ ids: [String], sobre elemento: ElementoColaEstudio) -> Bool {
        guard let origen = ids.first.flatMap(UUID.init(uuidString:)), origen != elemento.id, pendientes.contains(where: { $0.id == origen }),
              let destino = pendientes.firstIndex(where: { $0.id == elemento.id }) else { return false }
        return intentar(TextosZona02c.t("cola.orden-error")) { try almacen.reordenarElementoColaEstudio(origen, aIndicePendiente: destino) }
    }

    @ViewBuilder
    private func acciones(_ elemento: ElementoColaEstudio, puesto: Int?, trabajo: TrabajoEstudio?) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            switch elemento.estado {
            case .enviando, .esperandoMotor, .enCurso, .cancelando:
                Button(TextosZona02c.t(elemento.estado == .cancelando ? "estudio.parando" : "estudio.parar")) {
                    Task { await almacen.cancelarElementoColaEstudio(elemento.id) }
                }
                .disabled(elemento.estado == .cancelando || trabajo?.cancelable == false)
            case .pendiente:
                Button(TextosZona02c.t("cola.hacer-ahora")) {
                    Task { await almacen.hacerElementoColaEstudioAhora(elemento.id) }
                }
                .accessibilityHint(TextosZona02c.t("cola.hacer-ahora-ayuda"))
                .accessibilityIdentifier("b4.estudio.cola.hacer-ahora")
                if let puesto {
                    MenuAccionesBrida(TextosZona02c.t("estudio.mas"), acciones: [
                        AccionMenuBrida(titulo: TextosZona02c.t("cola.hacer-ahora")) {
                            Task { await almacen.hacerElementoColaEstudioAhora(elemento.id) }
                        },
                        AccionMenuBrida(titulo: TextosZona02c.t("cola.subir"), habilitada: puesto > 0) { mover(elemento, a: puesto - 1) },
                        AccionMenuBrida(titulo: TextosZona02c.t("cola.bajar"), habilitada: puesto < pendientes.count - 1) { mover(elemento, a: puesto + 1) },
                        AccionMenuBrida(titulo: TextosZona02c.t("cola.quitar"), abreGrupo: true) { quitar(elemento) },
                    ], estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true)
                }
            case .fallido, .aplazado, .requiereRevision:
                Button(TextosZona02c.t("estudio.fallo.reintentar")) { reintentar(elemento) }.disabled(reencolando != nil)
                botonQuitar(elemento)
            case .completado, .cancelado:
                if porGuardar(elemento), let trabajo, let huella = trabajo.efimeraHuella {
                    Button(TextosZona02c.t("comun.guardar")) {
                        Task {
                            await gestionar(.guardar, jobId: trabajo.jobId, confirmacion: .trasClicExplicito(
                                accion: AccionGeneracionEfimera.guardar.verboFirmable, huella: huella))
                        }
                    }
                    Button(TextosZona02c.t("comun.descartar")) {
                        errorAccion = nil
                        porDescartar = SolicitudGeneracionEfimera(jobId: trabajo.jobId, huella: huella)
                    }
                } else {
                    botonQuitar(elemento)
                }
            }
        }
        .buttonStyle(.bridaSecundario)
        .disabled(almacen.gestionEfimeraId != nil)
        .fixedSize()
    }

    private func botonQuitar(_ elemento: ElementoColaEstudio) -> some View {
        Button { quitar(elemento) } label: {
            IconoPixel(.cerrar).foregroundStyle(Estilo.textoSecundario).frame(width: Estilo.altoControl, height: Estilo.altoControl)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(TextosZona02c.t("cola.quitar"))
        .tooltipBrida(TextosZona02c.t("cola.quitar"))
    }

    // MARK: - Operaciones

    /// Creada, sin guardar y con archivo: quitarla de la lista sería perderla.
    private func porGuardar(_ elemento: ElementoColaEstudio) -> Bool {
        guard elemento.estado == .completado, let t = almacen.resultadosColaEstudio[elemento.id] else { return false }
        return t.efimero && t.efimeraHuella != nil && !t.guardada && !t.descartada
    }

    @discardableResult
    private func intentar(_ causa: String? = nil, _ accion: () throws -> Void) -> Bool {
        errorAccion = nil
        do {
            try accion()
            return true
        } catch {
            errorAccion = causa ?? ErrorLegible.causa(error)
            return false
        }
    }

    private func mover(_ elemento: ElementoColaEstudio, a indice: Int) {
        intentar(TextosZona02c.t("cola.orden-error")) { try almacen.reordenarElementoColaEstudio(elemento.id, aIndicePendiente: indice) }
    }

    private func quitar(_ elemento: ElementoColaEstudio) { intentar { try almacen.retirarElementoColaEstudio(elemento.id) } }

    private func quitarHechas() {
        intentar { for elemento in elementos where Grupo.de(elemento.estado) == .hechas && !porGuardar(elemento) { try almacen.retirarElementoColaEstudio(elemento.id) } }
    }

    private func reintentar(_ elemento: ElementoColaEstudio) {
        errorAccion = nil
        reencolando = elemento.id
        Task {
            do { try await almacen.volverAPedir(elemento.id) } catch { errorAccion = ErrorLegible.causa(error) }
            reencolando = nil
        }
    }

    private func gestionar(_ accion: AccionGeneracionEfimera, jobId: String, confirmacion: ConfirmacionHumana) async {
        errorAccion = nil
        guard let id = almacen.resultadosColaEstudio.first(where: { $0.value.jobId == jobId })?.key else {
            errorAccion = ErrorLegible.causa(ErrorColaEstudio.elementoNoEncontrado)
            return
        }
        do {
            try await almacen.gestionarEfimeraElementoColaEstudio(id, accion: accion, confirmacion: confirmacion)
        } catch {
            errorAccion = ErrorLegible.causa(error)
        }
    }

    // MARK: - Sin lista

    private var vacia: some View {
        VStack(spacing: Estilo.espacioTarjeta) {
            IconoVacioSeccion(seccion: "estudio", icono: nil)
            Text(TextosZona02c.t("cola.sin-trabajos")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02c.t("cola.volver-estudio"), action: cerrar).buttonStyle(.bridaPrimario)
        }
        .frame(maxWidth: .infinity)
        .padding(Estilo.espacioSeccion * 1.5)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("b4.estudio.cola.vacia")
    }

    private func estadoError(_ causa: String, conCopia: Bool) -> some View {
        EstadoSinDatos(titulo: TextosZona02c.t("cola.error-lectura"),
                       causa: conCopia ? "\(causa) \(TextosZona02c.t("cola.copia-anterior"))" : causa, esError: true,
                       accion: TextosZona02c.t("comun.reintentar")) { almacen.recargarColaEstudio() }
            .enLinea()
            .padding(.horizontal, Estilo.espacioSeccion)
            .accessibilityIdentifier("b4.estudio.cola.error")
    }

    private func descripcion(_ aviso: AvisoCargaCola) -> String {
        switch aviso {
        case .danado: TextosZona02c.t("cola.aviso-danado")
        case .directorioInseguro: TextosZona02c.t("cola.aviso-directorio-inseguro")
        case .entradasAisladas(let elementos, let borradores, _):
            TextosZona02c.t("cola.aviso-entradas-aisladas", "\(elementos)", "\(borradores)")
        }
    }

    // MARK: - Textos

    private func nombre(_ modalidad: ModalidadCola) -> String { modalidad.modalidadEstudio.titulo }

    private func resumen(_ contenido: ContenidoBorrador) -> String {
        // La descripción dice qué canción es; la letra, solo si no la hay.
        if case .musica(let borrador) = contenido, borrador.descripcion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(borrador.letra.prefix(180))
        }
        return contenido.resumen
    }

    /// Una frase: cómo está y, si algo la para, por qué.
    private func estado(_ elemento: ElementoColaEstudio, trabajo: TrabajoEstudio?) -> String {
        var partes: [String] = [nombre(elemento.modalidad)]
        if let grupo = almacen.colaEstudio.grupos.first(where: { $0.id == elemento.grupo }), grupo.lote > 1 {
            partes.append(TextosZona02c.t("cola.lote", "\(elemento.indiceEnGrupo + 1)", "\(grupo.lote)"))
        }
        switch elemento.estado {
        case .enCurso:
            partes.append(AvanceCreacion.frase(hechos: trabajo?.hechos, total: trabajo?.total, paso: trabajo?.paso))
        case .enviando: partes.append(TextosZona02c.t("estudio.avance.preparando"))
        case .esperandoMotor: partes.append(trabajo?.espera.map { ErrorLegible.legible($0.resumen()) } ?? TextosZona02c.t("cola.estado-esperando-motor"))
        case .aplazado, .fallido, .requiereRevision:
            partes.append((trabajo?.aplazado ?? elemento.motivo ?? trabajo?.error).map { ErrorLegible.legible($0) } ?? TextosZona02c.t("estudio.fallo.sin-causa"))
        case .completado:
            partes.append(TextosZona02c.t(trabajo?.guardada == true ? "cola.guardada" : trabajo?.descartada == true ? "cola.descartada" : "cola.estado-completado"))
        case .pendiente: partes.append(TextosZona02c.t("cola.estado-pendiente"))
        case .cancelando: partes.append(TextosZona02c.t("estudio.parando"))
        case .cancelado: partes.append(TextosZona02c.t("cola.estado-cancelado"))
        }
        return partes.joined(separator: " · ")
    }

    private func color(_ estado: EstadoElementoCola) -> Color {
        switch estado {
        case .fallido, .requiereRevision: Estilo.estadoError
        default: Estilo.textoSecundario
        }
    }

    @ViewBuilder
    private func resultado(_ trabajo: TrabajoEstudio, modalidad: ModalidadCola) -> some View {
        if modalidad == .musica || modalidad == .sfx, let salida = trabajo.salidas.first, let url = GaleriaGeneraciones.dentro(salida) {
            ReproductorOndaAudio(url: url, etiqueta: TextosZona02c.t(modalidad == .sfx ? "cola.reproductor-sfx" : "cola.reproductor-musica"))
                .frame(maxWidth: 420, alignment: .leading)
                .padding(.top, Estilo.espacioMicro)
        } else if let previa = trabajo.vistaPrevia, !previa.isEmpty {
            ImagenGeneracion(ruta: previa, lado: 320, llena: true,
                             descripcion: TextosZona02c.t(modalidad == .video ? "cola.primer-fotograma" : "cola.resultado-imagen"))
                .frame(width: 96, height: 96)
                .marcoBrida(pieza: .control)
                .padding(.top, Estilo.espacioMicro)
        }
    }
}
