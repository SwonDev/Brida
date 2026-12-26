//
//  VistaBusquedaArtefactos.swift — «Buscar por significado» en Galería
//
//  Una sola decisión en esta pantalla: encontrar una salida propia por lo que
//  dice, no por su nombre. Arriba la consulta y los filtros; abajo los resultados
//  con su procedencia y un botón que abre el original. El panel del índice queda
//  al lado, con progreso, último indexado, errores y raíces autorizadas.
//  Sin descargas, sin nube y sin duplicar ningún archivo.
//

import AppKit
import AVFoundation
import ImageIO
import GestorModelosCore
import SwiftUI

struct VistaBusquedaArtefactos: View {
    @Bindable var almacen: AlmacenArtefactosBusqueda
    /// Al pulsar «Buscar por texto» se vuelve al modo de texto conservando la consulta.
    let alBuscarPorTexto: () -> Void
    @AppStorage("galeria.artefactos.barraPlegada") private var barraPlegada = false
    @State private var fechaDesdeTexto = ""
    @State private var fechaHastaTexto = ""
    @State private var errorFechaPersonalizada: String?
    @State private var segundoFotogramaTexto = "0"
    @State private var errorSegundoFotograma: String?
    @State private var confirmandoBorrado = false

    /// Valida el segundo introducido para buscar por fotograma; nunca convierte texto inválido en 0 en silencio.
    static func analizarSegundoFotograma(_ texto: String) -> (segundo: Double?, error: String?) {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        if limpio.isEmpty {
            return (0, nil)
        }
        let normalizado = limpio.replacingOccurrences(of: ",", with: ".")
        guard let valor = Double(normalizado), valor.isFinite, valor >= 0 else {
            return (nil, TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.001"))
        }
        return (valor, nil)
    }

    /// Etiqueta legible del modo de precisión sin jerga interna (BF16 / 4bit).
    static func textoModoPrecision(_ raw: String?) -> String {
        switch raw?.lowercased() {
        case "4bit": return TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.002")
        default: return TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.003")
        }
    }

    /// Línea de resumen de modelo visible en la barra de estado, sin jerga técnica.
    static func resumenModeloVisible(modeloId: String, nombre: String, cuantizacion: String?) -> String {
        if modeloId == "mistral-multimodal-embed-1b" {
            return "\(nombre) · \(textoModoPrecision(cuantizacion))"
        }
        return nombre
    }

    /// Se calcula en cada lectura: el idioma puede cambiar con la app abierta.
    private static var modalidades: [(valor: String, titulo: String)] { [
        (valor: "", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.004")),
        (valor: "imagen", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.005")),
        (valor: "video", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.006")),
        (valor: "audio", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.007")),
        (valor: "prompt", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.008")),
        (valor: "documento", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.009")),
        (valor: "3d", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.010")),
    ] }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            barra
            filtros
            lineaEstado
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    // La decisión de esta pantalla es encontrar un artefacto: los
                    // resultados van primero y el estado del índice queda debajo.
                    contenidoResultados
                    panelIndice
                }
                .padding(.horizontal, Estilo.espacioMargen)
                .padding(.vertical, Estilo.espacioTarjeta)
            }
            .barrasBrida()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
#if !BRIDA_SIN_CAPTURAS
            if let escenario = ArgumentosCaptura.artefactos() {
                almacen.aplicarSemillaCaptura(
                    escenario, raizFixture: ArgumentosCaptura.artefactosFixture())
                return
            }
#endif
            await almacen.cargar()
            if let consultaSem = ArgumentosCaptura.valor("galeria-consulta-semantica"),
               !consultaSem.isEmpty {
                almacen.consulta = consultaSem
                await almacen.buscar()
            }
        }
        .dialogoBrida(
            TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.091"), isPresented: $confirmandoBorrado,
            mensaje: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.092", [String(archivosIndexados)]),
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.093"),
                                          destructiva: true) {
                Task { await almacen.borrarIndice() }
            }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.011"))
        .estadoS76(MatrizEstados.celda("galeria-busqueda-semantica")
            ?? MatrizEstados.pestanasGaleria[0])
    }

    // MARK: - Consulta y filtros

    private var barra: some View {
        BarraFiltrosBrida(
            consulta: Binding(get: { almacen.consulta }, set: { almacen.consulta = $0 }),
            indicacion: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.012"),
            seccion: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.013"),
            activos: chips,
            vista: .constant(.lista),
            plegada: $barraPlegada,
            mostrarVista: false,
            alEnviar: buscar,
            mostrarMenuFiltros: false,
            limpiar: limpiarFiltros,
            orden: { EmptyView() },
            filtros: { EmptyView() })
    }

    private var filtros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            LayoutFiltrosGaleria(separacion: Estilo.espacioControl, controles: [
                AnyView(MenuBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.014"), opciones: Self.modalidades,
                                  seleccion: $almacen.modalidad)),
                AnyView(MenuBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.015"), opciones: Self.opcionesFecha,
                                  seleccion: Binding(
                                      get: { almacen.periodoFecha.rawValue },
                                      set: { valor in
                                          guard let periodo = PeriodoFechaArtefactos(rawValue: valor) else { return }
                                          seleccionarPeriodoFecha(periodo)
                                      }))),
                AnyView(MenuBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.016"), opciones: opcionesModelo,
                                  seleccion: Binding(
                                      get: { almacen.modelo ?? "" },
                                      set: { almacen.modelo = $0.isEmpty ? nil : $0 }))),
            ])
            HStack(spacing: Estilo.espacioControl) {
                Button {
                    Task { await almacen.buscarPorImagen() }
                } label: {
                    HStack(spacing: 6) {
                        IconoPixel(.galeriaGeneraciones)
                        Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.017"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.018"))
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.019"))
                Button {
                    let validacion = Self.analizarSegundoFotograma(segundoFotogramaTexto)
                    if let err = validacion.error {
                        errorSegundoFotograma = err
                        return
                    }
                    errorSegundoFotograma = nil
                    let seg = validacion.segundo ?? 0
                    Task { await almacen.buscarPorFotograma(segundo: seg) }
                } label: {
                    HStack(spacing: 6) {
                        IconoPixel(.capturarFotograma)
                        Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.020"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.021"))
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.022"))
                Spacer(minLength: 0)
            }
            if let visual = almacen.consultaVisual {
                HStack(spacing: Estilo.espacioControl) {
                    InsigniaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.023"), tono: .activo)
                    Text(visual.descripcion)
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.texto)
                        .lineLimit(1)
                    if case let .fotograma(ruta, _, etiqueta) = visual {
                        CampoTextoBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.024"), texto: Binding(
                            get: { segundoFotogramaTexto },
                            set: {
                                segundoFotogramaTexto = $0
                                errorSegundoFotograma = nil
                            }))
                            .frame(width: Estilo.escalado(72))
                            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.025"))
                        Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.026")) {
                            let validacion = Self.analizarSegundoFotograma(segundoFotogramaTexto)
                            if let err = validacion.error {
                                errorSegundoFotograma = err
                                return
                            }
                            errorSegundoFotograma = nil
                            let seg = validacion.segundo ?? 0
                            Task { await almacen.buscarPorFotograma(ruta: ruta, segundo: seg, etiqueta: etiqueta) }
                        }
                        .buttonStyle(.bridaSecundario)
                    }
                    Spacer(minLength: 0)
                    Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.027")) {
                        errorSegundoFotograma = nil
                        almacen.limpiarConsultaVisual()
                    }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.028"))
                }
                .padding(.horizontal, Estilo.espacioControl)
                .padding(.vertical, Estilo.espacioMicro)
                .background(Estilo.relleno, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            }
            if let errorSegundoFotograma {
                Text(errorSegundoFotograma)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(errorSegundoFotograma)
                    .accessibilityIdentifier("artefactos-error-fotograma")
            }
            if almacen.periodoFecha == .personalizado {
                rangoFechaPersonalizado
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
    }

    private static var opcionesFecha: [(valor: String, titulo: String)] {
        PeriodoFechaArtefactos.allCases.map { (valor: $0.rawValue, titulo: $0.titulo) }
    }

    private var rangoFechaPersonalizado: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.029"))
                    CampoTextoBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.030"), texto: $fechaDesdeTexto)
                        .frame(width: Estilo.escalado(160))
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.031"))
                        .accessibilityIdentifier("artefactos-fecha-desde")
                }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.032"))
                    CampoTextoBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.030"), texto: $fechaHastaTexto)
                        .frame(width: Estilo.escalado(160))
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.033"))
                        .accessibilityIdentifier("artefactos-fecha-hasta")
                }
                Spacer(minLength: 0)
            }
            if let errorFechaPersonalizada {
                Text(errorFechaPersonalizada)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(errorFechaPersonalizada)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.034"))
        .onChange(of: fechaDesdeTexto) { _, _ in _ = actualizarRangoFechaPersonalizado() }
        .onChange(of: fechaHastaTexto) { _, _ in _ = actualizarRangoFechaPersonalizado() }
    }

    private func seleccionarPeriodoFecha(_ periodo: PeriodoFechaArtefactos) {
        almacen.seleccionarPeriodoFecha(periodo)
        errorFechaPersonalizada = nil
        guard periodo == .personalizado else { return }
        fechaDesdeTexto = RangoFechaArtefactos.textoVisible(almacen.desde, calendario: .current) ?? ""
        fechaHastaTexto = RangoFechaArtefactos.textoVisible(almacen.hasta, calendario: .current) ?? ""
        _ = actualizarRangoFechaPersonalizado()
    }

    @discardableResult
    private func actualizarRangoFechaPersonalizado() -> Bool {
        guard let desde = RangoFechaArtefactos.fecha(texto: fechaDesdeTexto, calendario: .current),
              let hasta = RangoFechaArtefactos.fecha(texto: fechaHastaTexto, calendario: .current)
        else {
            errorFechaPersonalizada = TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.035")
            return false
        }

        almacen.seleccionarRangoPersonalizado(desde: desde, hasta: hasta)
        errorFechaPersonalizada = nil
        if let desdeNormalizado = RangoFechaArtefactos.textoVisible(almacen.desde, calendario: .current),
           fechaDesdeTexto != desdeNormalizado {
            fechaDesdeTexto = desdeNormalizado
        }
        if let hastaNormalizado = RangoFechaArtefactos.textoVisible(almacen.hasta, calendario: .current),
           fechaHastaTexto != hastaNormalizado {
            fechaHastaTexto = hastaNormalizado
        }
        return true
    }

    private var opcionesModelo: [(valor: String, titulo: String)] {
        var vistos = Set<String>()
        var opciones = [(valor: "", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.036"))]
        for resultado in almacen.resultados {
            guard let id = resultado.modelo?.etiqueta, !id.isEmpty, vistos.insert(id).inserted else { continue }
            opciones.append((valor: id, titulo: id))
        }
        if let elegido = almacen.modelo, !vistos.contains(elegido) {
            opciones.append((valor: elegido, titulo: elegido))
        }
        return opciones
    }

    private var chips: [FiltroActivoBrida] {
        var lista: [FiltroActivoBrida] = []
        if !almacen.modalidad.isEmpty {
            let titulo = Self.modalidades.first { $0.valor == almacen.modalidad }?.titulo ?? almacen.modalidad
            lista.append(FiltroActivoBrida(id: "modalidad", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.037", [String(describing: (titulo))])) {
                almacen.modalidad = ""
            })
        }
        if almacen.periodoFecha != .todo {
            let titulo: String
            if almacen.periodoFecha == .personalizado,
               let desde = almacen.desde, let hasta = almacen.hasta {
                titulo = TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.038", [String(describing: (desde)), String(describing: (hasta))])
            } else {
                titulo = TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.039", [String(describing: (almacen.periodoFecha.titulo))])
            }
            lista.append(FiltroActivoBrida(id: "fecha", titulo: titulo) {
                almacen.seleccionarPeriodoFecha(.todo)
            })
        }
        if let modelo = almacen.modelo {
            lista.append(FiltroActivoBrida(id: "modelo", titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.040", [String(describing: (modelo))])) { almacen.modelo = nil })
        }
        return lista
    }

    private func limpiarFiltros() {
        almacen.modalidad = ""
        almacen.seleccionarPeriodoFecha(.todo)
        almacen.modelo = nil
    }

    private func buscar() {
        guard !almacen.consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if almacen.periodoFecha == .personalizado, !actualizarRangoFechaPersonalizado() { return }
        Task { await almacen.buscar() }
    }

    // MARK: - Estado

    private var lineaEstado: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            switch almacen.fase {
            case .inactivo:
                InsigniaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.041"), tono: .neutro)
            case .buscando:
                InsigniaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.042"), tono: .trabajando)
            case .listo:
                InsigniaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.043"), tono: .activo)
            case .error:
                InsigniaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.044"), tono: .error)
            case .sinEmbedding:
                InsigniaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.045"), tono: .aviso)
            }
            if let cubierto = almacen.cubierto {
                Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.046", [String(describing: (cubierto.indexados)), String(describing: (cubierto.total)), String(describing: (cubierto.conError)), String(describing: (resumenModeloLinea))]))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
            } else {
                Text(resumenModeloLinea)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Estilo.espacioMargen)
    }

    @ViewBuilder
    private var contenidoResultados: some View {
        switch almacen.fase {
        case .inactivo:
            vistaVacia(titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.047"),
                       detalle: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.048"))
        case .buscando:
            VStack(spacing: Estilo.espacioControl) {
                BarraCapacidad(fraccion: 1, tinte: Estilo.acento, altura: 4).frame(maxWidth: 240)
                Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.049"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
        case let .error(mensaje):
            aviso(titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.050"), detalle: mensaje, tono: .error) {
                Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.051")) { buscar() }.buttonStyle(.bridaSecundario)
            }
        case let .sinEmbedding(mensaje):
            aviso(titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.052"),
                  detalle: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.053", [String(describing: (mensaje))]), tono: .trabajando) {
                Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.054")) { alBuscarPorTexto() }
                    .buttonStyle(.bridaPrimario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.055"))
            }
        case .listo:
            if almacen.resultados.isEmpty {
                vistaVacia(titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.056"),
                           detalle: (almacen.cubierto?.indexados ?? 0) == 0
                           ? TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.057")
                           : TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.058"))
            } else {
                PanelBrida(titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.059"),
                           detalle: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.060", [String(describing: (almacen.resultados.count))])) {
                    LazyVStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        ForEach(almacen.resultados, id: \.id) { resultado in
                            filaResultado(resultado)
                        }
                    }
                }
            }
        }
    }

    private func vistaVacia(titulo: String, detalle: String) -> some View {
        VStack(spacing: Estilo.espacioControl) {
            IconoPixel(.vacioSemantica, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
            Text(titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(detalle).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .multilineTextAlignment(.center).frame(maxWidth: 520)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .accessibilityElement(children: .combine)
    }

    private func aviso<Acciones: View>(titulo: String, detalle: String,
                                       tono: InsigniaBrida.Tono,
                                       @ViewBuilder acciones: () -> Acciones) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            InsigniaBrida(titulo, tono: tono)
            Text(verbatim: detalle)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack { acciones(); Spacer(minLength: 0) }
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cajaBrida()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(titulo). \(detalle)")
    }

    // MARK: - Resultado

    private func filaResultado(_ resultado: ResultadoArtefacto) -> some View {
        let ubicacion = PresentacionResultadoArtefacto.ubicacion(resultado)
        let nombre = PresentacionResultadoArtefacto.nombreVisible(resultado)
        let modelo = PresentacionResultadoArtefacto.nombreModelo(resultado)
        return HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            MiniaturaArtefacto(resultado: resultado,
                               url: almacen.urlAutorizadaParaMiniatura(resultado),
                               lado: 44)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(verbatim: nombre)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .lineLimit(2)
                    .seleccionBrida()
                    .tooltipBrida(resultado.rutaLogica)
                HStack(spacing: Estilo.espacioControl) {
                    InsigniaBrida(PresentacionResultadoArtefacto.etiquetaTipo(resultado.modalidad),
                                  tono: resultado.modalidad == "3d" ? .desconocido : .activo)
                    if !ubicacion.isEmpty {
                        Text(ubicacion).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                    if let fecha = resultado.fecha {
                        Text(FormatoNumeros.fecha(texto: fecha)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    Text(PresentacionResultadoArtefacto.modoRanking(resultado.modo))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                if let modelo, !modelo.isEmpty {
                    Text(modelo).font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                }
                if resultado.modalidad == "3d" {
                    Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.061"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: Estilo.espacioControl) {
                if resultado.modalidad == "imagen" || resultado.modalidad == "video" {
                    Button {
                        Task {
                            await almacen.buscarPorImagen(
                                ruta: resultado.ruta,
                                etiqueta: URL(fileURLWithPath: resultado.rutaLogica).lastPathComponent)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            IconoPixel(.semantica)
                            Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.062"))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .tooltipBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.063"))
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.064", [String(describing: (nombre))]))
                }
                Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.065")) { _ = almacen.abrir(resultado) }
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .tooltipBrida(resultado.rutaLogica)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.066", [String(describing: (nombre))]))
            }
        }
        .padding(Estilo.espacioControl)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        .tooltipBrida(resultado.rutaLogica)
        .accessibilityIdentifier("artefactos-resultado-\(resultado.id)")
    }

    // MARK: - Panel del índice

    private var resumenModeloLinea: String {
        Self.resumenModeloVisible(
            modeloId: almacen.modeloEmbed,
            nombre: almacen.nombreModeloEmbedActivo,
            cuantizacion: almacen.estadoIndice?.cuantizacionEmbed)
    }

    private var opcionesModeloEmbed: [(valor: String, titulo: String)] {
        almacen.opcionesSelectorModeloEmbed
    }

    private var panelIndice: some View {
        PanelBrida(
            titulo: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.067"),
            detalle: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.068")) {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    HStack(alignment: .center, spacing: Estilo.espacioControl) {
                        if !opcionesModeloEmbed.isEmpty {
                            MenuBrida(
                                TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.069"),
                                opciones: opcionesModeloEmbed,
                                seleccion: Binding(
                                    get: { almacen.modeloEmbed },
                                    set: { nuevo in Task { await almacen.cambiarModeloEmbed(nuevo) } }))
                        }
                        if let ram = almacen.estadoIndice?.ramLibreGib {
                            Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.089", [
                                FormatoNumeros.gib(ram),
                                Self.textoModoPrecision(almacen.estadoIndice?.cuantizacionEmbed)]))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 0)
                    }
                    if let motivoRam = almacen.estadoIndice?.aplazadoRam, !motivoRam.isEmpty {
                        Text(verbatim: motivoRam)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.estadoTrabajando)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    BarraCifrasBrida(cifras: cifrasIndice,
                                     fraccion: almacen.estadoIndice?.progreso?.fraccion,
                                     tinte: almacen.estadoIndice?.trabajando == true
                                         ? Estilo.estadoTrabajando : Estilo.acento)
                    if almacen.estadoIndice?.trabajando == true {
                        Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.070", [String(describing: (almacen.estadoIndice?.progreso?.hechos ?? 0)), String(describing: (almacen.estadoIndice?.progreso?.total ?? 0))]))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .accessibilityIdentifier("artefactos-indexando")
                    }
                    Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.071", [String(describing: (textoActualizado(almacen.estadoIndice?.actualizado)))]))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    if let errores = almacen.estadoIndice?.errores, !errores.isEmpty {
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.072"))
                            ForEach(errores.prefix(3)) { error in
                                Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.073", [String(describing: (error.codigo)), String(describing: (error.mensaje)), String(describing: (error.ruta ?? TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.088")))]))
                                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                                    .lineLimit(2)
                            }
                        }
                    }
                    if let aviso = almacen.aviso {
                        Text(verbatim: aviso)
                            .font(Estilo.ayuda)
                            .foregroundStyle(almacen.avisoEsError ? Estilo.estadoError : Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("artefactos-aviso-operacion")
                    }
                    ReglaBrida()
                    HStack(spacing: Estilo.espacioControl) {
                        Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.074")) { Task { await almacen.reindexar() } }
                            .buttonStyle(.bridaPrimario)
                            .disabled(almacen.indexando)
                            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.075"))
                        Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.076")) { Task { await almacen.anadirRaiz() } }
                            .buttonStyle(.bridaSecundario)
                            .disabled(almacen.indexando)
                            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.077"))
                        Spacer(minLength: 0)
                        Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.090")) { confirmandoBorrado = true }
                            .buttonStyle(.bridaSecundario)
                            .disabled(archivosIndexados == 0 || almacen.indexando || almacen.estadoIndice?.trabajando == true)
                            .accessibilityIdentifier("artefactos-borrar-indice")
                    }
                    raicesVista
                }
            }
    }

    private var archivosIndexados: Int { almacen.estadoIndice?.archivos?.indexados ?? 0 }

    private var cifrasIndice: [CifraBarra] {
        [
            CifraBarra(etiqueta: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.078"),
                       valor: String(archivosIndexados)),
            CifraBarra(etiqueta: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.079"),
                       valor: String(almacen.estadoIndice?.archivos?.total ?? 0)),
            CifraBarra(etiqueta: TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.080"),
                       valor: String(almacen.estadoIndice?.archivos?.conError ?? 0)),
        ]
    }

    private var raicesVista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.081"))
            if almacen.raices.isEmpty {
                Text(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.082")).font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
            } else {
                ForEach(almacen.raices) { raiz in
                    HStack(spacing: Estilo.espacioControl) {
                        InsigniaBrida(raiz.origen == "defecto" ? TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.083") : TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.084"),
                                      tono: raiz.origen == "defecto" ? .activo : .desconocido)
                        Text(raiz.ruta).font(Estilo.procedencia).foregroundStyle(Estilo.texto)
                            .lineLimit(1).seleccionBrida()
                        Spacer(minLength: 0)
                        if raiz.origen == "usuario" {
                            Button(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.027")) { Task { await almacen.quitarRaiz(raiz.ruta) } }
                                .buttonStyle(.bridaSecundario)
                                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.085", [String(describing: (raiz.ruta))]))
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("artefactos-raices")
    }

    private func textoActualizado(_ valor: Double?) -> String {
        guard let valor else { return TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.086") }
        return FormatoNumeros.fechaAbreviada(Date(timeIntervalSince1970: valor))
    }
}

// MARK: - Miniatura

struct MiniaturaArtefacto: View {
    let resultado: ResultadoArtefacto
    /// Ya validada por el almacén contra las raíces autorizadas; nunca una ruta cruda del JSON.
    let url: URL?
    /// Lado cuadrado en puntos (40 pt en «Parecidos a este», 44 pt en resultados). Esquinas rectas según DESIGN.md.
    var lado: CGFloat = 44

    @State private var imagenCargada: NSImage?

    var body: some View {
        Group {
            if let imagen = imagenCargada {
                Image(nsImage: imagen).resizable().scaledToFill()
            } else {
                IconoPixel(icono).foregroundStyle(Estilo.iconoTerciario)
            }
        }
        .frame(width: lado, height: lado)
        .clipped()
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistabusquedaartefactossw.087", [String(describing: (resultado.modalidad))]))
        .task(id: claveCarga) {
            guard let url else {
                imagenCargada = nil
                return
            }
            if let enCache = Self.cache.object(forKey: claveCarga as NSString) {
                imagenCargada = enCache
                return
            }
            let modalidad = resultado.modalidad
            let pixeles = Int(ceil(lado * 2))
            let img = await Task.detached(priority: .userInitiated) {
                await Self.generarMiniatura(de: url, modalidad: modalidad, pixeles: pixeles)
            }.value
            guard !Task.isCancelled else { return }
            if let img {
                Self.cache.setObject(img, forKey: claveCarga as NSString)
            }
            imagenCargada = img
        }
    }

    private var claveCarga: String {
        "\(url?.path ?? "")|\(resultado.modalidad)|\(Int(lado))"
    }

    private var icono: IconoBrida {
        switch resultado.modalidad {
        case "imagen": return .imagenNoDisponible
        case "audio": return .generarVoz
        case "video": return .generarVideo
        case "3d": return .generar3D
        case "documento": return .planificarDescarga
        case "prompt": return .modalidadTexto
        default: return .galeriaGeneraciones
        }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        return c
    }()

    nonisolated private static func generarMiniatura(de url: URL, modalidad: String, pixeles: Int) async -> NSImage? {
        if modalidad == "imagen" {
            guard let fuente = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(
                    fuente, 0,
                    [kCGImageSourceCreateThumbnailFromImageAlways: true,
                     kCGImageSourceThumbnailMaxPixelSize: max(80, pixeles),
                     kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        if modalidad == "video" {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            let ladoPx = CGFloat(max(80, pixeles))
            gen.maximumSize = CGSize(width: ladoPx, height: ladoPx)
            let tiempos = [CMTime(seconds: 0.2, preferredTimescale: 600), .zero]
            for tiempo in tiempos {
                if let resultado = try? await gen.image(at: tiempo) {
                    let cg = resultado.image
                    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
            return nil
        }
        return nil
    }
}
