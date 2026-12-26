import GestorModelosCore
import SwiftUI

/// La primera vez que se abre Brida, y siempre que se pida desde Ayuda: si está todo listo y, si no, qué falta.
struct VistaPrimeraEjecucion: View {
    /// Hay una hoja encima: detrás no se ofrece ayuda que nadie puede pulsar.
    var tapada = false
    var leerPermisoAvisos: @MainActor () async -> EstadoPermisoAvisos = { await NotificacionesBrida.compartidas.leerEstadoPermiso() }
    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var navegacion
    @Environment(EstadoPrimeraEjecucion.self) private var estado
    @State private var permisoAvisos = EstadoPermisoAvisos.comprobando
    @State private var asistente = false
    @State private var puestaEnMarcha = false

    private var filas: [(titulo: String, explicacion: String,
                         resultado: EstadoComprobacionInicial, consulta: String)] {
        let almacenamiento = almacen.nombreAlmacenamiento
        return [
            (TextosZona02d.t("arranque.servicio-local"), TextosZona02d.t("arranque.servicio-local-explicacion"),
             Self.estadoBackend(almacen.inicio, modelos: modelos),
             TextosZona02d.t("arranque.servicio-local-consulta")),
            (almacenamiento.titulo, TextosZona02d.t("arranque.almacenamiento-explicacion"),
             Self.estadoAlmacenamiento(almacen.almacenamiento, almacenamiento: almacenamiento),
             TextosZona02d.t("arranque.almacenamiento-consulta", "\(almacenamiento.enFrase)")),
            (TextosZona02d.t("comun.motores"), TextosZona02d.t("arranque.motores-explicacion"),
             Self.estadoMotores(almacen.motoresCatalogo),
             TextosZona02d.t("arranque.motores-consulta")),
            (TextosZona02d.t("arranque.permiso-avisos"), permisoAvisos.explicacion,
             Self.estadoPermiso(permisoAvisos),
             TextosZona02d.t("arranque.permiso-avisos-consulta"))
        ]
    }

    /// Lo que de verdad impide usar algo. Un permiso sin decidir o una lectura de hace un rato no lo es.
    private var problemas: [Int] { filas.indices.filter { if case .error = filas[$0].resultado { true } else { false } } }
    /// Con algo mal a la vista no hace falta esperar a los modelos para decirlo.
    private var comprobando: Bool { modelos.pendiente && problemas.isEmpty || filas.contains { $0.resultado == .comprobando } }
    private var modelos: LecturaModelos { LecturaModelos(almacen.inventario) }
    /// Modelos con los que se puede hablar ya; nil si no se han podido leer.
    private var conQuienHablar: Int? { modelos.filas?.count(where: InicioGaleria.conversa) }

    /// Una frase y un botón. La lista entera, en «Más detalles».
    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(titular).font(Estilo.encabezado).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
                    Text(frase).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                accionPrincipal
            }
            if !comprobando, !problemas.isEmpty { lista(problemas) }
            DivulgacionProgresivaBrida {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    lista(Array(filas.indices.filter { !problemas.contains($0) || comprobando }))
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        Button(TextosZona02d.t("banda.volver-a-comprobar")) { estado.repetirDesdeAyuda() }
                            .accessibilityHint(TextosZona02d.t("arranque.volver-a-comprobar-pista"))
                        Button(TextosZona02d.t("arranque.configurar-biblioteca-boton")) { asistente = true }
                            .accessibilityHint(TextosZona02d.t("arranque.configurar-biblioteca-pista"))
                        Button(TextosZona02d.t("arranque.puesta-en-marcha-boton")) { puestaEnMarcha = true }
                            .accessibilityHint(TextosZona02d.t("arranque.puesta-en-marcha-pista"))
                    }
                    .buttonStyle(.bridaSecundario)
                }
            }
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cajaBrida()
        .accessibilityElement(children: .contain)
        .task(id: estado.revision) { await comprobar() }
        .onAppear { estado.marcarPrimeraVezPresentada() }
        .hojaBrida(isPresented: $asistente, titulo: TextosZona02d.t("arranque.configurar-biblioteca")) { VistaAsistentePrimeraEjecucion() }
        .hojaBrida(isPresented: $puestaEnMarcha, titulo: TextosZona02d.t("inicio.puesta-en-marcha"),
                   anchoMaximo: 1120, pieFijo: true) { VistaPuestaEnMarcha() }
    }

    private var titular: String {
        if comprobando { return TextosZona02d.t("arranque.mirando") }
        if !problemas.isEmpty || conQuienHablar == nil { return TextosZona02d.t("arranque.con-problemas") }
        // Con modelos de otras cosas falta uno para conversar, no «un modelo».
        return TextosZona02d.t(conQuienHablar != 0 ? "arranque.titulo"
            : modelos.ninguno ? "arranque.falta-modelo" : "arranque.falta-modelo-conversar")
    }

    private var frase: String {
        if comprobando { return TextosZona02d.t("arranque.mirando-frase") }
        if !problemas.isEmpty { return TextosZona02d.t("arranque.con-problemas-frase") }
        guard let conQuienHablar else { return TextosZona02d.t("arranque.modelos-sin-leer") }
        return conQuienHablar == 0 ? TextosZona02d.t("inicio.lectura-sin-modelos")
            : TextosZona02d.cantidad(conQuienHablar, uno: "arranque.listo-uno", varios: "arranque.listo-otros")
    }

    @ViewBuilder
    private var accionPrincipal: some View {
        if !comprobando, problemas.isEmpty, conQuienHablar == 0 {
            Button(TextosZona02d.t("inicio.elegir-primer-modelo")) { puestaEnMarcha = true }.buttonStyle(.bridaPrimario)
        } else {
            Button(TextosZona02d.t("arranque.entendido")) { estado.ocultar() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02d.t("arranque.ocultar-accesible"))
                .accessibilityHint(TextosZona02d.t("arranque.ocultar-pista"))
        }
    }

    private func lista(_ indices: [Int]) -> some View {
        let filas = filas
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(indices.enumerated()), id: \.element) { orden, indice in
                let fila = filas[indice]
                if orden > 0 { ReglaBrida() }
                FilaComprobacionInicial(
                    titulo: fila.titulo,
                    explicacion: fila.explicacion,
                    resultado: fila.resultado,
                    etiquetaAccion: TextosZona02d.t("arranque.abrir-autopiloto-para", fila.titulo),
                    pistaAccion: TextosZona02d.t("arranque.abrir-autopiloto-pista"),
                    orden: indices.count - orden,
                    accion: accion(fila.resultado, consulta: fila.consulta))
            }
        }
        .accessibilityRepresentation {
            RepresentacionAccesibleLista(filas: indices.map { indice in
                let fila = filas[indice]
                return RepresentacionAccesibleComprobacion(
                    titulo: fila.titulo,
                    explicacion: fila.explicacion,
                    estado: fila.resultado.valorAccesible,
                    etiquetaAccion: TextosZona02d.t("arranque.abrir-autopiloto-para", fila.titulo),
                    pistaAccion: TextosZona02d.t("arranque.abrir-autopiloto-pista"),
                    accion: accion(fila.resultado, consulta: fila.consulta))
            })
        }
    }

    private func comprobar() async {
        guard estado.mostrar else { return }

        async let backend: Void = cargarBackend(forzar: estado.repeticiones > 0)
        async let volumen: Void = almacen.cargarAlmacenamiento()
        async let motores: Void = almacen.cargarCatalogoMotores()
        async let permiso = leerPermisoAvisos()
        let (_, _, _, permisoActual) = await (backend, volumen, motores, permiso)
        permisoAvisos = permisoActual
    }

    private func cargarBackend(forzar: Bool) async {
        if forzar {
            await almacen.cargarInicio()
        } else {
            await almacen.cargarSiHaceFalta(Seccion.inicio)
        }
    }

    /// La pregunta al Asistente, solo donde hay algo que mirar y a la vista.
    private func accion(_ resultado: EstadoComprobacionInicial, consulta: String) -> (() -> Void)? {
        guard resultado.pideAyuda, !tapada, !asistente, !puestaEnMarcha else { return nil }
        return { abrirAutopiloto(consulta: consulta) }
    }

    private func abrirAutopiloto(consulta: String) {
        almacen.asistente.entrada = consulta
        almacen.asistente.entradaExternaPendiente = false
        almacen.asistente.tarea = .diagnosticar
        almacen.asistente.herramienta = .estado
        navegacion.abrirAsistente(.diagnostico)
    }

    private static func estadoBackend(_ estado: EstadoSeccionDatos<SaludInicio>, modelos: LecturaModelos) -> EstadoComprobacionInicial {
        switch estado.fase {
        case .cargando:
            .comprobando
        case .listo, .vacio, .obsoleto:
            .correcto(TextosZona02d.t(modelos.ninguno ? "arranque.estado-conectado-vacio" : "arranque.estado-conectado"))
        case .error:
            .error(TextosZona02d.t("arranque.estado-servicio-error"))
        }
    }

    private static func estadoAlmacenamiento(
        _ estado: EstadoSeccionDatos<RespuestaAlmacenamiento>,
        almacenamiento: NombreAlmacenamiento
    ) -> EstadoComprobacionInicial {
        switch estado.fase {
        case .cargando:
            return .comprobando
        case .listo, .obsoleto:
            guard let volumen = estado.valor?.volumen else {
                return .error(TextosZona02d.t("arranque.estado-volumen-sin-informar"))
            }
            guard volumen.montado else {
                return .aviso(TextosZona02d.t("arranque.estado-volumen-desconectado", "\(almacenamiento.alInicio)"))
            }
            return .correcto(TextosZona02d.t("arranque.estado-volumen-conectado", "\(almacenamiento.alInicio)"))
        case .vacio:
            return .correcto(TextosZona02d.t("arranque.estado-volumen-sin-elegir"))
        case .error:
            return .error(TextosZona02d.t("arranque.estado-volumen-error", "\(almacenamiento.de)"))
        }
    }

    private static func estadoMotores(
        _ estado: EstadoSeccionDatos<RespuestaMotores>
    ) -> EstadoComprobacionInicial {
        switch estado.fase {
        case .cargando:
            .comprobando
        case .listo, .obsoleto:
            .correcto(TextosZona02d.cantidad(estado.valor?.motores.count ?? 0, uno: "arranque.estado-catalogo-leido-uno", varios: "arranque.estado-catalogo-leido-otros"))
        case .vacio:
            .aviso(TextosZona02d.t("arranque.estado-catalogo-vacio"))
        case .error:
            .error(TextosZona02d.t("arranque.estado-catalogo-error"))
        }
    }

    private static func estadoPermiso(_ estado: EstadoPermisoAvisos) -> EstadoComprobacionInicial {
        switch estado {
        case .comprobando:
            .comprobando
        case .permitido:
            .correcto(TextosZona02d.t("arranque.estado-avisos-permitido"))
        case .sinDecidir:
            .correcto(TextosZona02d.t("arranque.estado-avisos-sindecidir"))
        case .denegado:
            .aviso(TextosZona02d.t("arranque.estado-avisos-denegado"))
        case .desconocido:
            .error(TextosZona02d.t("arranque.estado-avisos-error"))
        }
    }
}

struct FilaComprobacionInicial: View {
    let titulo: String
    let explicacion: String
    let resultado: EstadoComprobacionInicial
    let etiquetaAccion: String
    let pistaAccion: String
    var orden = 0
    /// `nil`: no hay nada que diagnosticar y no se ofrece.
    let accion: (() -> Void)?

    private var texto: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(titulo)
                .font(Estilo.fuente(.boton))
                .foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Label {
                Text(resultado.etiqueta)
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.texto)
            } icon: {
                IconoPixel(resultado.icono)
                    .foregroundStyle(resultado.color)
            }
            Text(explicacion)
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(titulo)
        .accessibilityValue(TextosZona02d.t("comun.dos-partes", "\(resultado.valorAccesible)", "\(explicacion)"))
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var botonAutopiloto: some View {
        if let accion {
            Button(TextosZona02d.t("comun.autopiloto"), action: accion)
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(etiquetaAccion)
                .accessibilityHint(pistaAccion)
                .accessibilityAddTraits(.isButton)
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                texto
                Spacer(minLength: Estilo.espacioMicro)
                botonAutopiloto
            }
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                texto
                botonAutopiloto
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Estilo.espacioGrupo)
        .accessibilitySortPriority(Double(orden))
    }
}

private extension EstadoPermisoAvisos {
    var explicacion: String {
        switch self {
        case .comprobando: TextosZona02d.t("arranque.permiso-explicacion-comprobando")
        case .permitido: TextosZona02d.t("arranque.permiso-explicacion-permitido")
        case .sinDecidir: TextosZona02d.t("arranque.permiso-explicacion-sindecidir")
        case .denegado: TextosZona02d.t("arranque.permiso-explicacion-denegado")
        case .desconocido: TextosZona02d.t("arranque.permiso-explicacion-desconocido")
        }
    }
}
