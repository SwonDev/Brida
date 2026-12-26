//
//  VistaPerfiles.swift — perfiles de inferencia por modelo
//
//  Una tabla densa con la barra de filtros contraíble. La fila dice el valor
//  efectivo y su procedencia; la hoja edita los campos que el motor admite y el
//  backend valida los rangos antes de escribir. No hay títulos repetidos, ni
//  paneles anidados: las reglas separan las zonas, como en el resto de Brida.
//

import GestorModelosCore
import SwiftUI

/// Resultado visible de una acción en Perfiles: éxito neutro sin botón de reintento,
/// frente a error rojo con su acción de reintento.
struct AvisoPerfiles: Equatable, Sendable {
    enum Tipo: Equatable, Sendable {
        case exito
        case error
    }

    let tipo: Tipo
    let texto: String

    var esError: Bool { tipo == .error }
    var muestraReintentar: Bool { tipo == .error }

    static func exito(_ texto: String) -> Self { Self(tipo: .exito, texto: texto) }
    static func error(_ texto: String) -> Self { Self(tipo: .error, texto: texto) }
}

enum ColumnaPerfil: String, Hashable, Sendable {
    case modelo, motor, preset, contexto, temperatura, origen, acciones
}

enum ColumnasPerfil {
    static func compacta(ancho: CGFloat) -> Bool { ancho / Estilo.escalaLetra < 1000 }
    /// Ni quitando «De quién» caben todas con la letra actual.
    static func estrecha(ancho: CGFloat) -> Bool {
        let columnas = GeometriaTablaBrida.conLetra(todas(compacta: true).map(\.ancho), escala: Estilo.escalaLetra,
                                                    anchoTotal: nil, espacio: Estilo.espacioGrupo)
        return GeometriaTablaBrida.anchoMinimo(columnas, espacio: Estilo.espacioGrupo) > ancho
    }
    static func para(ancho: CGFloat) -> [ColumnaTabla<ColumnaPerfil>] {
        todas(compacta: compacta(ancho: ancho), estrecha: estrecha(ancho: ancho))
    }

    /// `estrecha`: el motor pasa bajo el nombre, para que los botones no se salgan del margen.
    static func todas(compacta: Bool, estrecha: Bool = false) -> [ColumnaTabla<ColumnaPerfil>] {
        var columnas: [ColumnaTabla<ColumnaPerfil>] = [
            ColumnaTabla(.modelo, TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.001"), ancho: .flexible(minimo: 144)),
            ColumnaTabla(.motor, TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.002"), ancho: .fijo(84)),
            ColumnaTabla(.preset, TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.003"), ancho: .fijo(96)),
            ColumnaTabla(.contexto, TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.004"), ancho: .fijo(84), alineacion: .fin),
            ColumnaTabla(.temperatura, TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.005"), ancho: .fijo(64), alineacion: .fin),
        ]
        if !compacta {
            columnas.append(ColumnaTabla(.origen, TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.006"), ancho: .fijo(136)))
        }
        if estrecha { columnas.removeAll { $0.clave == .motor } }
        columnas.append(ColumnaTabla(.acciones, TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.007"), ancho: .fijo(212), alineacion: .fin))
        return columnas
    }
}

struct VistaPerfiles: View {
    @Environment(AlmacenApp.self) private var almacen
    @State private var consulta = ""
    @State private var motorFiltro: String?
    @State private var presetFiltro: String?
    @State private var plegada = false
    @State private var modo: ModoVistaBrida = .lista
    @State private var densidad: DensidadVistaBrida = .comoda
    @State private var ancho: CGFloat = 1000
    @State private var editando: FilaPerfilInferencia?
    @State private var viendoDetalle: FilaPerfilInferencia?
    @State private var confirmandoRestablecer: FilaPerfilInferencia?
    @State private var aviso: AvisoPerfiles?
    @State private var ultimoReintento: (() -> Void)?

    private var filas: [FilaPerfilInferencia] { almacen.filasPerfiles }
    private var sinPersonalizar: [FilaPerfilInferencia] { filas.filter { !$0.personalizado } }

    private var filtradas: [FilaPerfilInferencia] {
        let q = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        return filas.filter { fila in
            (!q.isEmpty ? (fila.nombre.localizedStandardContains(q) || fila.id.localizedStandardContains(q)) : true)
                && (motorFiltro.map { fila.motor == $0 } ?? true)
                && (presetFiltro.map { fila.perfil.claveOrigen == $0 } ?? true)
        }
    }

    private var motores: [String] { Array(Set(filas.map(\.motor))).sorted() }
    private var presets: [String] {
        let propios = almacen.perfiles.valor?.presets.map(\.nombre) ?? []
        return Array(Set(propios + filas.map(\.perfil.claveOrigen))).sorted()
    }

    private var activos: [FiltroActivoBrida] {
        var chips: [FiltroActivoBrida] = []
        if let motorFiltro {
            chips.append(FiltroActivoBrida(id: "motor", titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.008", [String(describing: (PresentacionEvento.motorPresentado(motorFiltro) ?? motorFiltro))])) { self.motorFiltro = nil })
        }
        if let presetFiltro {
            chips.append(FiltroActivoBrida(id: "preset", titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.009", [String(describing: (PresentacionPerfiles.preset(presetFiltro)))])) { self.presetFiltro = nil })
        }
        return chips
    }

    var body: some View {
        contenidoPrincipal
    }

    /// Contenido de la sección; el indicador «Actualizando…» se superpone sin mover el layout.
    private var contenidoPrincipal: some View {
        ContenedorSeccion {
            contenido
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        }
        .cabeceraBrida(
            subtitulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.010"),
            marca: almacen.perfiles.marca,
            indicador: IndicadorCabecera.desde(almacen.perfiles)
        )
        .task {
            await LecturaAlEntrar.perfiles(almacen)
            // «Restablecer» en una sola orden de captura: deja la fila sin personalizar ni activa.
            if let ident = ArgumentosCaptura.valor("restablecer") {
                _ = await almacen.restablecerPerfil(id: ident)
            }
            // Solo capturas: abre el editor de un modelo concreto sin clics ni fundidos.
            // Tras «restablecer» toma la fila ya actualizada, para evidenciar el pie
            // Guardar/Restablecer con los valores del motor.
            if let ident = ArgumentosCaptura.valor("editar"),
               let fila = almacen.filasPerfiles.first(where: { $0.id == ident }) {
                editando = fila
            }
        }
        .hojaBrida(item: $editando, titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.011"), pieFijo: true) { fila in
            EditarPerfilVista(
                fila: fila,
                alPedirRestablecer: {
                    editando = nil
                    confirmandoRestablecer = fila
                }
            ) { resultado in
                aviso = resultado
                ultimoReintento = nil
            }
        }
        .hojaBrida(item: $viendoDetalle, titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.012")) { fila in
            let actualizada = filas.first(where: { $0.id == fila.id }) ?? fila
            DetallePerfilVista(
                fila: actualizada,
                nombre: almacen.nombreVisibleModelo(actualizada.id) ?? actualizada.nombre,
                contexto: almacen.contexto(de: actualizada),
                limites: almacen.perfiles.valor?.limites[actualizada.motor],
                alEditar: {
                    viendoDetalle = nil
                    editando = actualizada
                },
                alActivar: {
                    viendoDetalle = nil
                    activarFila(actualizada)
                },
                alRestablecer: {
                    viendoDetalle = nil
                    confirmandoRestablecer = actualizada
                }
            )
        }
        .dialogoBrida(
            TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.013"),
            isPresented: Binding(
                get: { confirmandoRestablecer != nil },
                set: { if !$0 { confirmandoRestablecer = nil } }
            ),
            mensaje: confirmandoRestablecer.map { fila in
                let nombre = almacen.nombreVisibleModelo(fila.id) ?? fila.nombre
                return fila.activo
                    ? TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.014", [String(describing: (nombre))])
                    : TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.015", [String(describing: (nombre))])
            } ?? "",
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.016"), destructiva: true) {
                if let fila = confirmandoRestablecer {
                    confirmandoRestablecer = nil
                    restablecerFila(fila)
                }
            }
        )
    }

    @ViewBuilder
    private var contenido: some View {
        PorPiezas(espacio: Estilo.espacioTarjeta) {
            if let motivo = almacen.perfiles.errorInstantanea {
                AvisoInstantanea(motivo: motivo, hora: almacen.perfiles.horaInstantanea) {
                    Task { await almacen.cargarPerfiles() }
                }
            }
            barra
            // También mientras se leen: casi siempre hay alguno, y así la tabla no baja al llegar.
            if !sinPersonalizar.isEmpty || almacen.perfiles.fase == .cargando {
                HStack(spacing: Estilo.espacioControl) {
                    MenuAccionesBrida(
                        TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.017"),
                        acciones: sinPersonalizar.map { fila in
                            let nombre = almacen.nombreVisibleModelo(fila.id) ?? fila.nombre
                            return AccionMenuBrida(titulo: nombre) { editando = fila }
                        }
                    )
                    .disabled(sinPersonalizar.isEmpty)
                    Text(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.018"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            if let aviso {
                vistaAviso(aviso)
            }
            resultados
        }
    }

    private func vistaAviso(_ aviso: AvisoPerfiles) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(aviso.esError ? .error : .aplicado)
                .foregroundStyle(aviso.esError ? Estilo.estadoError : Estilo.estadoActivo)
                .accessibilityHidden(true)
            Text(aviso.texto)
                .font(Estilo.ayuda)
                .foregroundStyle(aviso.esError ? Estilo.estadoError : Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Estilo.espacioMicro)
            if aviso.muestraReintentar {
                Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.019")) {
                    if let accion = ultimoReintento {
                        accion()
                    } else {
                        Task { await almacen.cargarPerfiles() }
                    }
                }
                .buttonStyle(.bridaSecundario)
            }
            Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.020")) {
                self.aviso = nil
                self.ultimoReintento = nil
            }
            .buttonStyle(.bridaSecundario)
        }
        .padding(Estilo.espacioGrupo)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay {
            Estilo.forma(.panel).strokeBorder(aviso.esError ? Estilo.estadoError : Estilo.linea, lineWidth: 1)
        }
    }

    private func activarFila(_ fila: FilaPerfilInferencia) {
        let nombre = almacen.nombreVisibleModelo(fila.id) ?? fila.nombre
        Task {
            if let error = await almacen.activarPerfil(id: fila.id) {
                aviso = .error(error)
                ultimoReintento = { activarFila(fila) }
            } else {
                aviso = .exito(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.021", [String(describing: (nombre))]))
                ultimoReintento = nil
            }
        }
    }

    private func restablecerFila(_ fila: FilaPerfilInferencia) {
        let nombre = almacen.nombreVisibleModelo(fila.id) ?? fila.nombre
        Task {
            if let error = await almacen.restablecerPerfil(id: fila.id) {
                aviso = .error(error)
                ultimoReintento = { restablecerFila(fila) }
            } else {
                aviso = .exito(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.022", [String(describing: (nombre))]))
                ultimoReintento = nil
            }
        }
    }

    private var barra: some View {
        BarraFiltrosBrida(
            consulta: $consulta, indicacion: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.023"), seccion: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.024"),
            activos: activos, vista: $modo, densidad: $densidad,
            recuento: !almacen.perfiles.fase.sePuedeContar ? "" : TextosZona02b.texto(
                filtradas.count == 1 ? "zona02b.perfilesvistaperfilesswift.097" : "zona02b.perfilesvistaperfilesswift.098",
                [FormatoNumeros.entero(filtradas.count)]),
            plegada: $plegada,
            mostrarVista: false, mostrarMenuFiltros: true,
            limpiar: { consulta = ""; motorFiltro = nil; presetFiltro = nil },
            orden: { EmptyView() },
            filtros: {
                EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.002"))
                    .accessibilityAddTraits(.isHeader)
                ForEach(motores, id: \.self) { motor in
                    FiltroOpcionBrida(titulo: PresentacionEvento.motorPresentado(motor) ?? motor, elegida: motorFiltro == motor) {
                        motorFiltro = motorFiltro == motor ? nil : motor
                    }
                }
                ReglaBrida()
                EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.025"))
                    .accessibilityAddTraits(.isHeader)
                ForEach(presets, id: \.self) { preset in
                    FiltroOpcionBrida(titulo: PresentacionPerfiles.preset(preset), elegida: presetFiltro == preset) {
                        presetFiltro = presetFiltro == preset ? nil : preset
                    }
                }
            }
        )
    }

    /// Nombre de cada fila. Si dos modelos comparten nombre visible («Qwen2.5 0.5B Instruct» y su
    /// variante 4bit), su insignia de formato los separa: ninguna fila queda idéntica a otra.
    private func nombresDeFilas(_ filas: [FilaPerfilInferencia]) -> [String: String] {
        NombreModelo.nombresDeFilas(filas.map { fila in
            (id: fila.id, nombre: almacen.nombreVisibleModelo(fila.id) ?? fila.nombre,
             insignias: NombreModelo.visible(fila.id).insignias)
        })
    }

    @ViewBuilder
    private var resultados: some View {
        switch almacen.perfiles.fase {
        case .cargando:
            EstadoCargando(seccion: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.026"), forma: .tablaSuelta,
                           columnas: { ColumnasEsqueleto.desde(ColumnasPerfil.para(ancho: Estilo.anchoEnPlano($0))) })
        case let .error(causa):
            EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.027"), causa: causa, esError: true,
                           detalle: almacen.perfiles.detalle) {
                Task { await almacen.cargarPerfiles() }
            }.centrado()
        case .vacio:
            EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.028"),
                           causa: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.029"),
                           esError: false) {
                Task { await almacen.cargarPerfiles() }
            }.centrado()
        case .listo, .obsoleto:
            if filtradas.isEmpty {
                EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.030"),
                               causa: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.031"),
                               esError: false, accion: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.032")) {
                    consulta = ""; motorFiltro = nil; presetFiltro = nil
                }.centrado()
            } else {
                let nombres = nombresDeFilas(filtradas)
                TablaBrida(tabla: "perfiles",
                           columnas: ColumnasPerfil.para(ancho: Estilo.anchoEnPlano(ancho)),
                           datos: filtradas) { fila in
                    FilaPerfilTabla(
                        fila: fila,
                        nombre: nombres[fila.id] ?? fila.nombre,
                        contexto: almacen.contexto(de: fila),
                        compacta: ColumnasPerfil.compacta(ancho: Estilo.anchoEnPlano(ancho)),
                        estrecha: ColumnasPerfil.estrecha(ancho: Estilo.anchoEnPlano(ancho)),
                        editar: { editando = fila },
                        activar: { activarFila(fila) },
                        verDetalle: { viendoDetalle = fila },
                        restablecer: (fila.personalizado || fila.activo)
                            ? { confirmandoRestablecer = fila }
                            : nil
                    )
                }
            }
        }
    }
}

/// Fila con las mismas columnas que la cabecera: cifras a la derecha y texto a la izquierda.
struct FilaPerfilTabla: View {
    let fila: FilaPerfilInferencia
    /// Nombre visible del modelo («Hy4 Flash»); el id crudo no se muestra en la tabla.
    let nombre: String
    let contexto: Int
    let compacta: Bool
    var estrecha = false
    let editar: () -> Void
    let activar: () -> Void
    var verDetalle: (() -> Void)? = nil
    var restablecer: (() -> Void)? = nil

    private var columnas: [ColumnaTabla<ColumnaPerfil>] { ColumnasPerfil.todas(compacta: compacta, estrecha: estrecha) }

    private var motor: some View {
        Text(PresentacionEvento.motorPresentado(fila.motor) ?? fila.motor)
            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
    }

    private var accionesSecundarias: [AccionMenuBrida] {
        var lista: [AccionMenuBrida] = []
        if let verDetalle {
            lista.append(AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.033"), accion: verDetalle))
        }
        if let restablecer {
            let etiqueta = fila.activo ? TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.034") : TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.013")
            lista.append(AccionMenuBrida(titulo: etiqueta, destructiva: true, accion: restablecer))
        }
        return lista
    }

    var body: some View {
        FilaTablaBrida(tabla: "perfiles", columnas: columnas) { (columna: ColumnaTabla<ColumnaPerfil>) in
            switch columna.clave {
            case .modelo:
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    HStack(spacing: Estilo.espacioControl) {
                        // En la ventana mínima un nombre largo sigue debajo: cortado, dos modelos parecidos se confunden.
                        Text(nombre).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .tooltipBrida(nombre)
                        if fila.activo {
                            InsigniaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.035"), tono: .activo)
                        }
                    }
                    if estrecha { motor }
                }
                .medirContenidoTabla()
            case .motor:
                motor.medirContenidoTabla()
            case .preset:
                Text(PresentacionPerfiles.preset(fila.perfil.claveOrigen)).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).lineLimit(1)
                    .medirContenidoTabla()
            case .contexto:
                Text(FormatoNumeros.contexto(contexto, de: fila.perfil.contextoModelo)).font(Estilo.mono(12))
                    .foregroundStyle(Estilo.textoEnfasis).monospacedDigit().medirContenidoTabla()
            case .temperatura:
                Text(FormatoNumeros.decimal(fila.perfil.temperatura, fraccion: 2...2)).font(Estilo.mono(12))
                    .foregroundStyle(Estilo.textoEnfasis).monospacedDigit().medirContenidoTabla()
            case .origen:
                Text(PresentacionPerfiles.deQuien(fila))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                    .medirContenidoTabla()
            case .acciones:
                HStack(spacing: Estilo.espacioMicro) {
                    Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.038"), action: editar)
                        .buttonStyle(.bridaSecundario)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.039", [String(describing: (nombre))]))
                    // Solo hay algo que activar cuando la persona ha guardado un perfil suyo y no es el que se usa.
                    if fila.puedeActivarse {
                        Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.040"), action: activar)
                            .buttonStyle(.bridaSecundario)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            .tooltipBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.041"))
                            .accessibilityLabel(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.042", [String(describing: (nombre))]))
                    }
                    if !accionesSecundarias.isEmpty {
                        MenuAccionesBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.043"), acciones: accionesSecundarias)
                    }
                }
                .medirContenidoTabla()
            }
        }
    }
}

/// Hoja de detalle de solo lectura con todos los parámetros efectivos del perfil.
private struct DetallePerfilVista: View {
    let fila: FilaPerfilInferencia
    let nombre: String
    let contexto: Int
    let limites: LimitesMotorPerfil?
    let alEditar: () -> Void
    let alActivar: () -> Void
    let alRestablecer: () -> Void
    @Environment(\.cerrarBrida) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        Text(nombre).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                        if fila.activo {
                            InsigniaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.035"), tono: .activo)
                        } else if fila.personalizado {
                            InsigniaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.044"), tono: .neutro)
                        }
                    }
                    Text(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.045", [String(describing: (PresentacionEvento.motorPresentado(fila.motor) ?? fila.motor)), String(describing: (PresentacionPerfiles.valores(origen: fila.perfil.claveOrigen)))]))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    ReglaBrida()
                    EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.046"))
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.047"), FormatoNumeros.decimal(fila.perfil.temperatura, fraccion: 2...2), anchoClave: 176)
                    FilaClaveValor("Top-p", FormatoNumeros.decimal(fila.perfil.topP, fraccion: 2...2), anchoClave: 176)
                    if limites?.admiteTopK == true {
                        FilaClaveValor("Top-k", FormatoNumeros.entero(fila.perfil.topK), anchoClave: 176)
                    }
                    if limites?.admiteRepeticion == true {
                        FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.048"), FormatoNumeros.decimal(fila.perfil.repeticion, fraccion: 2...2), anchoClave: 176)
                    }
                    if limites?.admiteMinP == true {
                        FilaClaveValor("Min-p", FormatoNumeros.decimal(fila.perfil.minP, fraccion: 2...2), anchoClave: 176)
                    }
                    if limites?.admiteSemilla == true {
                        FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.049"), fila.perfil.semilla == -1 ? TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.050") : String(fila.perfil.semilla), anchoClave: 176)
                    }
                    if limites?.admitePenalizaciones == true {
                        FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.051"), FormatoNumeros.decimal(fila.perfil.presencia, fraccion: 2...2), anchoClave: 176)
                        FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.052"), FormatoNumeros.decimal(fila.perfil.frecuencia, fraccion: 2...2), anchoClave: 176)
                    }
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfiles.autor-titulo"), PresentacionPerfiles.delAutor(fila.autor), anchoClave: 176)
                    if let fuente = PresentacionPerfiles.fuenteAutor(fila.autorFuente) {
                        FilaClaveValor(TextosZona02b.texto("zona02b.perfiles.autor-fuente"), fuente, anchoClave: 176)
                    }
                    ReglaBrida()
                    EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.053"))
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.004"), FormatoNumeros.contexto(contexto), anchoClave: 176)
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.054"), FormatoNumeros.contexto(fila.perfil.contextoModelo), anchoClave: 176)
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.055"), "\(FormatoNumeros.entero(fila.perfil.maxTokens)) tokens", anchoClave: 176)
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.056"), TextosZona02b.texto(fila.perfil.origenContexto == "medido" ? "zona02b.perfiles.contexto-medido" : "zona02b.perfiles.contexto-modelo"), anchoClave: 176)
                    ReglaBrida()
                    EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.057"))
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.058"), fila.perfil.sistema.isEmpty ? TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.059") : fila.perfil.sistema, anchoClave: 176)
                    FilaClaveValor(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.060"), fila.perfil.plantilla.isEmpty ? TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.061", [String(describing: (fila.perfil.origenPlantilla))]) : fila.perfil.plantilla, anchoClave: 176)
                }
                .padding(Estilo.margenContenido)
            }
            .barrasBrida()
            .frame(maxHeight: .infinity)
            HStack(spacing: Estilo.espacioControl) {
                if fila.personalizado || fila.activo {
                    Button(fila.activo ? TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.034") : TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.016")) { alRestablecer() }
                        .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                }
                Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.038")) { alEditar() }
                    .buttonStyle(.bridaSecundario)
                if fila.puedeActivarse {
                    Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.040")) { alActivar() }
                        .buttonStyle(.bridaPrimario)
                        .tooltipBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.041"))
                }
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.020")) { dismiss() }
                    .buttonStyle(.bridaSecundario)
            }
            .padding(Estilo.margenContenido)
            .background(Estilo.superficie)
        }
        .frame(minWidth: 500, idealWidth: 580, minHeight: 420, idealHeight: 600)
    }
}

/// Hoja de edición: campos acotados, presets con nombre y restablecimiento.
struct EditarPerfilVista: View {
    let fila: FilaPerfilInferencia
    var alPedirRestablecer: (() -> Void)? = nil
    var alTerminar: ((AvisoPerfiles) -> Void)? = nil
    @Environment(AlmacenApp.self) private var almacen
    @Environment(\.cerrarBrida) private var dismiss
    @State private var temperatura: String
    @State private var topP: String
    @State private var topK: String
    @State private var repeticion: String
    @State private var minP: String
    @State private var semilla: String
    @State private var presencia: String
    @State private var frecuencia: String
    @State private var contexto: String
    @State private var maxTokens: String
    @State private var sistema: String
    @State private var plantilla: String
    @State private var preset: String
    @State private var mensaje: String?
    @State private var ocupado = false
    @State private var confirmandoRestablecer = false

    init(
        fila: FilaPerfilInferencia,
        alPedirRestablecer: (() -> Void)? = nil,
        alTerminar: ((AvisoPerfiles) -> Void)? = nil
    ) {
        self.fila = fila
        self.alPedirRestablecer = alPedirRestablecer
        self.alTerminar = alTerminar
        let p = fila.perfil
        _temperatura = State(initialValue: Self.numero(p.temperatura))
        _topP = State(initialValue: Self.numero(p.topP))
        _topK = State(initialValue: String(p.topK))
        _repeticion = State(initialValue: Self.numero(p.repeticion))
        _minP = State(initialValue: Self.numero(p.minP))
        _semilla = State(initialValue: String(p.semilla))
        _presencia = State(initialValue: Self.numero(p.presencia))
        _frecuencia = State(initialValue: Self.numero(p.frecuencia))
        _contexto = State(initialValue: String(p.contexto))
        _maxTokens = State(initialValue: String(p.maxTokens))
        _sistema = State(initialValue: p.sistema)
        _plantilla = State(initialValue: p.plantilla)
        _preset = State(initialValue: p.origen.hasPrefix("preset:")
                        ? String(p.origen.dropFirst("preset:".count)) : "equilibrado")
    }

    /// Nombre visible del modelo, el mismo que muestra Inicio (catálogo o derivado del id).
    private var nombre: String { almacen.nombreVisibleModelo(fila.id) ?? fila.nombre }
    private var limites: LimitesMotorPerfil? { almacen.perfiles.valor?.limites[fila.motor] }
    private var presets: [PresetInferencia] { almacen.perfiles.valor?.presets ?? [] }

    var body: some View {
        VStack(spacing: 0) {
        ScrollView {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                Text(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.062", [String(describing: (nombre))])).font(Estilo.encabezado)
            Text(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.063", [String(describing: (PresentacionEvento.motorPresentado(fila.motor) ?? fila.motor)), FormatoNumeros.contexto(fila.perfil.contextoModelo), String(describing: (PresentacionPerfiles.valores(origen: fila.perfil.claveOrigen)))]))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            ReglaBrida()
            EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.064"))
            campo(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.047"), texto: $temperatura)
            campo("Top-p", texto: $topP)
            if limites?.admiteTopK == true {
                campo("Top-k", texto: $topK)
            }
            if limites?.admiteRepeticion == true {
                campo(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.065"), texto: $repeticion)
            }
            if limites?.admiteMinP == true {
                campo(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.066"), texto: $minP)
            }
            if limites?.admiteSemilla == true {
                campo(TextosZona02e.t("app.vista-perfiles.semilla-1-aleatoria"), texto: $semilla)
            }
            if limites?.admitePenalizaciones == true {
                campo(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.067"), texto: $presencia)
                campo(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.068"), texto: $frecuencia)
            }
            if let linea = PresentacionPerfiles.lineaNoAdmite(
                topK: limites?.admiteTopK == true, minP: limites?.admiteMinP == true,
                repeticion: limites?.admiteRepeticion == true, semilla: limites?.admiteSemilla == true,
                penalizaciones: limites?.admitePenalizaciones == true) {
                Text(linea).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ReglaBrida()
            EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.053"))
            campo(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.069"), texto: $contexto)
            campo(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.070"), texto: $maxTokens)
            ReglaBrida()
            EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.058"))
            CampoTextoMultilineaNativoBrida(texto: $sistema,
                                            indicacion: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.095"))
                .frame(height: 72)
            EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.060"))
            CampoTextoMultilineaNativoBrida(texto: $plantilla,
                                            indicacion: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.096"))
                .frame(height: 72)
            Text(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.071", [String(describing: (fila.perfil.origenPlantilla))])).font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
            ReglaBrida()
            EtiquetaBrida(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.003"))
            SelectorBrida(opciones: presets.map { ($0.nombre, PresentacionPerfiles.preset($0.nombre)) }, seleccion: $preset,
                          etiquetaAccesible: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.072"))
            Text(presets.first { $0.nombre == preset }?.detalle ?? "")
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            .padding(Estilo.margenContenido)
        }
        .barrasBrida()
        .frame(maxHeight: .infinity)
        VStack(spacing: Estilo.espacioControl) {
                if let mensaje {
                    Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.016")) {
                        if let alPedirRestablecer {
                            alPedirRestablecer()
                        } else {
                            confirmandoRestablecer = true
                        }
                    }
                        .buttonStyle(.bridaSecundario)
                        .disabled(ocupado)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.073"))
                    Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.074")) { Task { await aplicarPreset() } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(ocupado)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.075", [String(describing: (PresentacionPerfiles.preset(preset))), String(describing: (nombre))]))
                    Spacer(minLength: Estilo.espacioMicro)
                    Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.076")) { dismiss() }.buttonStyle(.bridaSecundario)
                    Button(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.077")) { Task { await guardar() } }
                        .buttonStyle(.bridaPrimario).disabled(ocupado)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.078", [String(describing: (nombre))]))
                }
            }
            .padding(Estilo.margenContenido)
            .background(Estilo.superficie)
    }
    .frame(minWidth: 520, idealWidth: 600, minHeight: 420, idealHeight: 680)
    .dialogoBrida(
        TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.013"),
        isPresented: $confirmandoRestablecer,
        mensaje: fila.activo
            ? TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.014", [String(describing: (nombre))])
            : TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.015", [String(describing: (nombre))]),
        confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.016"), destructiva: true) {
            Task { await restablecer() }
        }
    )
    }

    private func campo(_ titulo: String, texto: Binding<String>) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .frame(width: Estilo.escalado(190), alignment: .leading)
            CampoTextoBrida(titulo, texto: texto)
                .frame(width: Estilo.escalado(140))
                .accessibilityLabel(titulo)
        }
    }

    private func guardar() async {
        guard let numero = Self.decimal(temperatura), let p = Self.decimal(topP),
              let k = Int(topK), let rep = Self.decimal(repeticion),
              let minimoP = Self.decimal(minP), let sem = Int(semilla),
              let pres = Self.decimal(presencia), let freq = Self.decimal(frecuencia),
              let ctx = Int(contexto), let max = Int(maxTokens) else {
            mensaje = TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.079")
            return
        }
        guard max <= ctx, ctx <= fila.perfil.contextoModelo else {
            mensaje = TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.080", [FormatoNumeros.contexto(fila.perfil.contextoModelo)])
            return
        }
        let perfil = PerfilInferenciaBrida(
            temperatura: numero, topP: p, topK: k, repeticion: rep,
            minP: minimoP, semilla: sem, presencia: pres, frecuencia: freq,
            contexto: ctx, maxTokens: max, sistema: sistema, plantilla: plantilla,
            origenPlantilla: plantilla.isEmpty ? "motor" : "usuario",
            origen: "manual", origenContexto: fila.perfil.origenContexto,
            motor: fila.motor, contextoModelo: fila.perfil.contextoModelo
        )
        ocupado = true
        let error = await almacen.guardarPerfil(id: fila.id, perfil: perfil)
        ocupado = false
        if let error {
            mensaje = error
        } else {
            alTerminar?(.exito(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.081", [String(describing: (nombre))])))
            dismiss()
        }
    }

    private func aplicarPreset() async {
        ocupado = true
        let error = await almacen.aplicarPreset(id: fila.id, preset: preset)
        if let error {
            mensaje = error
        } else {
            await almacen.cargarPerfiles()
            alTerminar?(.exito(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.082", [String(describing: (PresentacionPerfiles.preset(preset))), String(describing: (nombre))])))
            dismiss()
        }
        ocupado = false
    }

    private func restablecer() async {
        ocupado = true
        let error = await almacen.restablecerPerfil(id: fila.id)
        if let error {
            mensaje = error
        } else {
            await almacen.cargarPerfiles()
            alTerminar?(.exito(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.022", [String(describing: (nombre))])))
            dismiss()
        }
        ocupado = false
    }

    private static func numero(_ valor: Double) -> String { String(format: "%.2f", locale: IdiomaApp.localeActiva, valor) }

    private static func decimal(_ texto: String) -> Double? {
        Double(texto.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }
}

/// Textos de la hoja de Perfiles que no dependen de la vista: nombres de preset, origen de
/// los valores y el aviso de parámetros que el motor no admite.
enum PresentacionPerfiles {
    /// Nombres visibles de los presets conocidos; el id (que se guarda y se envía) no cambia.
    static var nombresPreset: [String: String] {
        [
            "equilibrado": TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.083"),
            "preciso": TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.084"),
            "creativo": TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.085"),
            "codigo": TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.086"),
            "recomendado": TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.087"),
            "medido": TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.036"),
            "editado": TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.090"),
        ]
    }

    /// Preset con mayúscula inicial: «preciso» → «Preciso». Un nombre desconocido se capitaliza sin más.
    static func preset(_ id: String) -> String {
        if let nombre = nombresPreset[id.lowercased()] { return nombre }
        return id.prefix(1).uppercased() + String(id.dropFirst())
    }

    /// Origen de los valores en la cabecera: «valores recomendados», «valores medidos»,
    /// «valores editados» o «valores del preset Preciso».
    static func valores(origen clave: String) -> String {
        switch clave.lowercased() {
        case "recomendado": return TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.088")
        case "medido": return TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.089")
        case "editado": return TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.091")
        default: return TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.092", [String(describing: (preset(clave)))])
        }
    }

    /// De quién son los valores que se envían. Los de partida los pone Brida, y solo se dicen del autor si coinciden.
    static func deQuien(_ fila: FilaPerfilInferencia) -> String {
        switch fila.perfil.claveOrigen {
        case "recomendado":
            return TextosZona02b.texto(sonDelAutor(fila) ? "zona02b.perfiles.del-autor" : "zona02b.perfiles.de-brida")
        case "medido": return TextosZona02b.texto("zona02b.perfiles.contexto-medido")
        default: return TextosZona02b.texto("zona02b.perfiles.tuyo")
        }
    }

    /// Si se envía todo lo que publica el autor: con un solo valor distinto ya no es lo que recomienda.
    private static func sonDelAutor(_ fila: FilaPerfilInferencia) -> Bool {
        guard let autor = fila.autor, autor.temperatura != nil else { return false }
        let perfil = fila.perfil
        return [(autor.temperatura, perfil.temperatura), (autor.topP, perfil.topP), (autor.topK, Double(perfil.topK)),
                (autor.minP, perfil.minP), (autor.repeticion, perfil.repeticion)].allSatisfy { suyo, enviado in suyo == nil || suyo == enviado }
    }

    /// «Temperatura 1,00 · Top-p 0,95», o que no consta.
    static func delAutor(_ autor: MuestreoAutor?) -> String {
        let partes = [(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.047"), autor?.temperatura), ("Top-p", autor?.topP),
                      ("Top-k", autor?.topK), ("Min-p", autor?.minP),
                      (TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.048"), autor?.repeticion)]
            .compactMap { nombre, valor in valor.map { "\(nombre) \(FormatoNumeros.decimal($0, fraccion: 0...2))" } }
        return partes.isEmpty ? TextosZona02b.texto("zona02b.perfiles.autor-sin-dato") : partes.joined(separator: " · ")
    }

    /// De dónde salió el muestreo del autor. Un identificador desconocido no se enseña.
    static func fuenteAutor(_ clave: String?) -> String? {
        switch clave {
        case "generation_config": return TextosZona02b.texto("zona02b.perfiles.fuente.generation-config")
        case "gguf": return TextosZona02b.texto("zona02b.perfiles.fuente.gguf")
        case "ficha": return TextosZona02b.texto("zona02b.perfiles.fuente.ficha")
        default: return nil
        }
    }

    /// Una sola línea con los parámetros que el motor no admite; nil si los admite todos.
    static func lineaNoAdmite(topK: Bool, minP: Bool, repeticion: Bool, semilla: Bool, penalizaciones: Bool) -> String? {
        var faltan: [String] = []
        if !topK { faltan.append("top-k") }
        if !minP { faltan.append("min-p") }
        if !repeticion { faltan.append(TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.093")) }
        if !semilla { faltan.append(TextosZona02b.texto("zona02b.perfiles.sin-semilla")) }
        if !penalizaciones { faltan.append(TextosZona02b.texto("zona02b.perfiles.sin-penalizaciones")) }
        return faltan.isEmpty ? nil : TextosZona02b.texto("zona02b.perfilesvistaperfilesswift.094") + faltan.joined(separator: ", ")
    }
}
