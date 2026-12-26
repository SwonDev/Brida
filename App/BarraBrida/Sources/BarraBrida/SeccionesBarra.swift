//
//  SeccionesBarra.swift — las secciones plegables del panel principal
//
//  A primera vista, qué ocupa la memoria, qué hay que resolver y lo que se está
//  descargando. Lo que no contesta a eso va en «Más», una sección por área. El
//  estado plegado se recuerda entre aperturas. Cada dato lleva su unidad y su acción; lo que no cabe lleva al
//  subpanel o a la app con un clic.
//

import GestorModelosCore
import SwiftUI

struct SeccionesBarra: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra
    let vistazo: VistazoBarra

    var body: some View {
        VStack(spacing: 0) {
            ConsumidoresBarra(vm: vm, instantanea: instantanea, conMemoria: vistazo.memoriaPorFila)
            ProgramasMemoriaBarraVista(programas: vm.programas)
            AvisosBarraVista(vm: vm, instantanea: instantanea)
            ActividadBarraVista(vm: vm, instantanea: instantanea)
            SeccionPlegableBarra(titulo: TextosZona02e.t("barra.seccion.mas"), resumen: vistazo.plegadas["mas"] ?? "",
                                 abierto: vm.estaAbierta("mas"), accion: { vm.alternarSeccion("mas", todas: $0) }) {
                VStack(spacing: 0) {
                    SeccionMotoresBarra(vm: vm, instantanea: instantanea, resumen: vistazo.plegadas["motores"] ?? "")
                    SeccionAlmacenamientoBarra(vm: vm, instantanea: instantanea, resumen: vistazo.plegadas["almacenamiento"] ?? "")
                    SeccionNovedadesBarra(vm: vm, instantanea: instantanea, resumen: vistazo.plegadas["novedades"] ?? "")
                    SeccionActividadRecienteBarra(vm: vm, instantanea: instantanea, resumen: vistazo.plegadas["actividadReciente"] ?? "")
                }
            }
        }
    }
}

// MARK: Qué ocupa la memoria

/// Los modelos cargados y lo que alguien abrió fuera de Brida. Lo que se puede quitar lleva su botón.
struct ConsumidoresBarra: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra
    let conMemoria: Bool

    var body: some View {
        if instantanea.hayMemoriaEnUso {
            titulo
            ModelosBarraVista(vm: vm, instantanea: instantanea, conMemoria: conMemoria)
            sueltos
            externos
            ServiciosBarraVista(servicios: instantanea.servicios, conMemoria: conMemoria)
        } else {
            TextoVacioBarra(texto: TextosZona02e.t("barra.vistazo.nada-cargado"))
        }
    }

    @ViewBuilder
    private var sueltos: some View {
        if !instantanea.sueltos.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBarra(texto: TextosZona02e.t("barra.proceso.sueltos"), color: DisenoBarra.trabajando)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                ForEach(instantanea.sueltos) { suelto in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suelto.nombre)
                                .font(DisenoBarra.lectura(11))
                                .foregroundStyle(DisenoBarra.texto)
                                .enteroBarra()
                            if let memoria = memoria(suelto) {
                                Text(memoria)
                                    .font(DisenoBarra.mono(11))
                                    .foregroundStyle(DisenoBarra.textoSecundario)
                                    .monospacedDigit()
                                    .enteroBarra()
                            }
                        }
                        Spacer(minLength: 4)
                        Button(TextosZona02e.t("barra.proceso.cerrar")) { vm.solicitar(.cerrarProceso(suelto.pid)) }
                            .buttonStyle(EstiloBotonBarra(mini: true))
                            .aroFocoBarra()
                            .help(TextosZona02e.t("barra.proceso.cerrar-help", suelto.nombre))
                            .accessibilityLabel(TextosZona02e.t("barra.proceso.cerrar-accesible", suelto.nombre))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    /// Ollama y LM Studio: ocupan memoria, pero los gobierna su propia app.
    @ViewBuilder
    private var externos: some View {
        if !instantanea.externos.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBarra(texto: TextosZona02e.t("barra.memoria.abiertos-fuera"))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                ForEach(instantanea.externos) { externo in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(externo.nombre)
                            .font(DisenoBarra.lectura(11))
                            .foregroundStyle(DisenoBarra.texto)
                            .enteroBarra()
                        Spacer(minLength: 4)
                        if let memoria = memoria(externo) {
                            Text(memoria)
                                .font(DisenoBarra.mono(11))
                                .foregroundStyle(DisenoBarra.texto)
                                .monospacedDigit()
                                .enteroBarra()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .help(externo.ayuda)
                }
            }
        }
    }

    func memoria(_ suelto: SueltoBarra) -> String? {
        conMemoria ? FormatoBarra.memoria(suelto.ramGib, minimo: suelto.minimoGib) : nil
    }

    func memoria(_ externo: ExternoBarra) -> String? {
        conMemoria ? FormatoBarra.memoria(externo.ramGib, minimo: externo.minimoGib) : nil
    }

    /// Con más de uno que quitar, el botón que los quita todos va junto al título, sin icono: ninguno lo dice mejor que sus palabras.
    @ViewBuilder
    private var titulo: some View {
        let variosQueQuitar = instantanea.modelosCargados.count + instantanea.sueltos.count > 1
        if !instantanea.modelosCargados.isEmpty || variosQueQuitar {
            HStack(spacing: 8) {
                if !instantanea.modelosCargados.isEmpty {
                    EtiquetaBarra(texto: TextosZona02e.t("barra.modelo.titulo")).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                if variosQueQuitar {
                    Button(TextosZona02e.t("barra.memoria.liberar-todo")) { vm.solicitar(.liberarTodo) }
                        .buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true))
                        .aroFocoBarra()
                        .fixedSize()
                        .help(TextosZona02e.t("barra.memoria.liberar-help"))
                        .accessibilityLabel(TextosZona02e.t("barra.memoria.liberar-accesible"))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }
}

// MARK: Generaciones y descargas

/// Lo que se está generando o descargando. En reposo no ocupa nada.
struct ActividadBarraVista: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra

    private var visibles: [DescargaBarra] {
        instantanea.descargasPausadas + instantanea.descargasEnCurso + instantanea.descargasPendientes
    }

    var body: some View {
        if instantanea.tareasEnCurso > 0 {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBarra(texto: TextosZona02e.t("barra.seccion.actividad"))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 16)
                    .padding(.top, 9)
                contenido
            }
            .padding(.bottom, 8)
            .overlay(alignment: .top) { ReglaBarra() }
        }
    }

    @ViewBuilder
    private var contenido: some View {
        if !instantanea.generaciones.enCurso.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(instantanea.generaciones.enCurso) { generacion in
                    FilaGeneracionBarra(generacion: generacion)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        if !visibles.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visibles) { descarga in
                    FilaDescargaBarra(vm: vm, descarga: descarga)
                }
            }
            .padding(.top, 6)
        }
    }
}

struct FilaGeneracionBarra: View {
    let generacion: GeneracionEnCursoBarra

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(TextosZona02e.t("barra.generacion.titulo"))
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.texto)
                Spacer(minLength: 8)
                Text(progreso)
                    .font(DisenoBarra.mono(11))
                    .foregroundStyle(DisenoBarra.texto)
                    .monospacedDigit()
                    .enteroBarra()
            }
            if let fraccion = generacion.fraccion {
                BarraCapacidad(fraccion: fraccion, tinte: DisenoBarra.enMarcha,
                               etiqueta: TextosZona02e.t("barra.generacion.etiqueta"))
            }
            Text(TextosZona02e.t("barra.generacion.en-curso", FormatoBarra.frescura(generacion.actualizado)))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02e.t("barra.generacion.accesible", progreso))
    }

    private var progreso: String {
        generacion.progresoTexto ?? TextosZona02e.t("barra.generacion.estado")
    }
}

// MARK: Motores y puertos

struct SeccionMotoresBarra: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra
    let resumen: String

    private var abierto: Bool { vm.estaAbierta("motores") }

    /// Los que están en marcha. Uno parado no es una avería: se enciende solo cuando alguien lo usa.
    nonisolated static func resumen(_ instantanea: InstantaneaBarra) -> String {
        let enMarcha = instantanea.servidores.count(where: \.activo) + instantanea.modelosImagen.count(where: \.activo)
        return enMarcha == 0 ? TextosZona02e.t("barra.motores.nada-en-marcha") : TextosZona02e.t("barra.motores.en-marcha", enMarcha)
    }

    var body: some View {
        SeccionPlegableBarra(titulo: TextosZona02e.t("barra.seccion.motores"), resumen: resumen, abierto: abierto,
                             accion: { vm.alternarSeccion("motores", todas: $0) }) {
            contenido
        }
    }

    @ViewBuilder
    private var contenido: some View {
        if !instantanea.servidores.isEmpty {
            // Lo que está en marcha, antes de lo que está en reposo.
            ForEach(instantanea.servidores.filter(\.activo) + instantanea.servidores.filter { !$0.activo }) { servidor in
                FilaServidorBarra(vm: vm, servidor: servidor)
            }
        }
        if !instantanea.modelosImagen.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBarra(texto: TextosZona02e.t("barra.motores.modelos-imagen"))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                ForEach(instantanea.modelosImagen) { modelo in
                    FilaModeloImagenBarra(vm: vm, modelo: modelo)
                }
            }
        }
        if instantanea.servidores.isEmpty && instantanea.modelosImagen.isEmpty {
            TextoVacioBarra(texto: TextosZona02e.t("barra.motores.vacio"),
                            ayuda: TextosZona02e.t("barra.motores.vacio-ayuda"))
        }
    }
}

struct FilaServidorBarra: View {
    let vm: BarraVM
    let servidor: ServidorBarra

    private var fijado: Bool {
        vm.instantanea?.retencion?.ajustes[servidor.modelo ?? ""]?.mantener == true
    }

    /// Por qué no se puede cargar ni descargar ahora; `nil` si se puede.
    private var motivoApagado: String? { vm.motivoParaNoTocarModelo(de: servidor) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(servidor.nombre)
                        .font(DisenoBarra.lectura(12))
                        .foregroundStyle(DisenoBarra.texto)
                        .enteroBarra()
                    if !detalle.isEmpty {
                        Text(detalle)
                            .font(DisenoBarra.lectura(11))
                            .foregroundStyle(DisenoBarra.textoSecundario)
                            .monospacedDigit()
                            .enteroBarra()
                    }
                }
                .help(ayuda)
                Spacer(minLength: 8)
                if fijado {
                    InsigniaBarra(texto: TextosZona02e.t("barra.modelo.fijado"), tono: .activo)
                }
                InsigniaBarra(texto: servidor.estadoTexto, tono: servidor.activo ? .activo : .neutro)
                if !servidor.propio { reiniciar }
            }
            if servidor.propio {
                HStack(spacing: 6) {
                    MenuPuertoBarra(vm: vm, servidor: servidor)
                        .menuStyle(.button)
                        .buttonStyle(EstiloBotonBarra(mini: true))
                        .aroFocoBarra()
                        .fixedSize()
                    ponerOQuitar
                }
            }
            if servidor.enVuelo, !servidor.propio {
                Text(TextosZona02e.t("barra.motores.reinicio-peticiones"))
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .enteroBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { ReglaBarra().opacity(0.6) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel([servidor.nombre, servidor.estadoTexto, detalle].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private var reiniciar: some View {
        Button(TextosZona02e.t("barra.motores.reiniciar")) { vm.solicitarReinicio(servidor) }
            .buttonStyle(EstiloBotonBarra(mini: true))
            .aroFocoBarra()
            .fixedSize()
            .disabled(vm.accionEnCurso != nil)
            .help(vm.motivoAccionEnCurso ?? TextosZona02e.t("barra.motores.reiniciar-accesible", servidor.nombre))
            .accessibilityLabel(TextosZona02e.t("barra.motores.reiniciar-accesible", servidor.nombre))
    }

    private var ponerOQuitar: some View {
        let titulo = TextosZona02e.t(servidor.activo ? "barra.motores.descargar" : "barra.motores.cargar")
        let accesible = TextosZona02e.t(servidor.activo ? "barra.modelo.descargar-accesible" : "barra.accion.cargar", servidor.nombre)
        return Button(titulo) {
            guard let modelo = servidor.modelo else { return }
            vm.solicitar(servidor.activo ? .descargarModelo(modelo) : .cargarModelo(modelo))
        }
        .buttonStyle(EstiloBotonBarra(mini: true))
        .aroFocoBarra()
        .disabled(motivoApagado != nil)
        .help(motivoApagado ?? accesible)
        .accessibilityLabel(accesible)
    }

    /// Un modelo dice su motor; un programa, el modelo que usa.
    private var detalle: String {
        if servidor.propio { return (servidor.motor ?? "").isEmpty ? "" : MotoresBarra.nombre(servidor.motor) }
        return servidor.modelo.map { TextosZona02e.t("barra.motores.sirve", nombre($0)) } ?? ""
    }

    private func nombre(_ modelo: String) -> String {
        vm.instantanea?.modelos.first { $0.id == modelo }?.nombre ?? NombreModelo.presentable(modelo)
    }

    /// El puerto es para quien conecta otro programa a mano: no se lee de un vistazo.
    private var ayuda: String {
        [servidor.activo ? nil : TextosZona02e.t("barra.motores.reposo-ayuda"),
         servidor.puerto.map { TextosZona02e.t("barra.motores.puerto-detalle", String($0)) }].compactMap(\.self).joined(separator: " · ")
    }
}

/// El puerto del servidor de un modelo: fijarlo, soltarlo o pasarlo a otro libre.
struct MenuPuertoBarra: View {
    let vm: BarraVM
    let servidor: ServidorBarra

    var body: some View {
        if let puerto = servidor.puerto {
            Menu(TextosBrida.texto("barra.puerto.menu", respaldo: "Puerto %@", causa: String(puerto))) {
                OpcionMenuBarra(titulo: TextosBrida.texto("barra.puerto.auto", respaldo: "Lo elige Brida"),
                                activo: !servidor.puertoFijo) { cambiar(a: nil) }
                OpcionMenuBarra(titulo: TextosBrida.texto("barra.puerto.fijar", respaldo: "Siempre el %@", causa: String(puerto)),
                                activo: servidor.puertoFijo) { cambiar(a: puerto) }
                Divider()
                if servidor.activo {
                    Text(TextosBrida.texto("barra.puerto.activo",
                                           respaldo: "Para usar otro puerto, quítalo antes de la memoria"))
                } else if let otro = Self.siguienteLibre(tras: puerto, servidores: vm.instantanea?.servidores ?? []) {
                    Button(TextosBrida.texto("barra.puerto.pasar", respaldo: "Pasar al %@", causa: String(otro))) {
                        cambiar(a: otro)
                    }
                }
            }
            .disabled(vm.accionEnCurso != nil)
            .help(vm.motivoAccionEnCurso ?? TextosBrida.texto("barra.puerto.menu", respaldo: "Puerto %@", causa: String(puerto)))
        }
    }

    private func cambiar(a puerto: Int?) { vm.solicitar(.puerto(id: servidor.clave, puerto: puerto)) }

    /// El primero que no tiene otro servidor de Brida; si lo ocupa un programa ajeno, el backend lo rechaza y dice cuál.
    nonisolated static func siguienteLibre(tras puerto: Int, servidores: [ServidorBarra]) -> Int? {
        let ocupados = Set(servidores.flatMap { [$0.puerto, $0.backendPuerto].compactMap(\.self) })
        return ((puerto + 1)..<(puerto + 100)).first { $0 <= 65535 && !ocupados.contains($0) }
    }
}

struct FilaModeloImagenBarra: View {
    let vm: BarraVM
    let modelo: ModeloImagenBarra

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(NombreModelo.presentable(modelo.id))
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.texto)
                        .enteroBarra()
                    InsigniaBarra(texto: modelo.activo ? TextosZona02e.t("barra.motores.modelo.activo") : TextosZona02e.t("barra.motores.modelo.inactivo"),
                                  tono: modelo.activo ? .activo : .neutro)
                }
                if let segundos = modelo.segundosPorImagen {
                    Text(TextosZona02e.t("barra.motores.segundos-imagen", FormatoNumeros.decimal(segundos, fraccion: 0...0)))
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .monospacedDigit()
                        .enteroBarra()
                }
            }
            Spacer(minLength: 4)
            if modelo.activo {
                Button(TextosZona02e.t("barra.accion.quitar-corto")) { vm.solicitar(.imagenDescargar(modelo.id)) }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .disabled(vm.accionEnCurso != nil)
                    .help(vm.motivoAccionEnCurso ?? TextosZona02e.t("barra.modelo.descargar-imagen-accesible", NombreModelo.presentable(modelo.id)))
                    .accessibilityLabel(TextosZona02e.t("barra.modelo.descargar-imagen-accesible", NombreModelo.presentable(modelo.id)))
            } else {
                Button(TextosZona02e.t("barra.motores.cargar")) { vm.solicitar(.imagenCargar(modelo.id)) }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .disabled(vm.accionEnCurso != nil)
                    .help(vm.motivoAccionEnCurso ?? TextosZona02e.t("barra.modelo.cargar-imagen-accesible", NombreModelo.presentable(modelo.id)))
                    .accessibilityLabel(TextosZona02e.t("barra.modelo.cargar-imagen-accesible", NombreModelo.presentable(modelo.id)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { ReglaBarra().opacity(0.6) }
        .help(TextosZona02e.t("barra.motores.puerto-detalle", String(modelo.puerto)))
    }
}

// MARK: Almacenamiento

struct SeccionAlmacenamientoBarra: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra
    let resumen: String

    private var abierto: Bool { vm.estaAbierta("almacenamiento") }
    private var filas: [AlmacenamientoConectado] { AlmacenamientoBarraVista.filas(instantanea) }

    nonisolated static func resumen(_ instantanea: InstantaneaBarra) -> String {
        let filas = AlmacenamientoBarraVista.filas(instantanea)
        if instantanea.discoConectado == false { return TextosZona02e.t("barra.almacenamiento.sin-almacenamiento") }
        if instantanea.almacenamientos == nil { return TextosZona02e.t("barra.almacenamiento.sin-inventario") }
        if filas.isEmpty { return TextosZona02e.t("barra.almacenamiento.ninguno") }
        let principal = filas.first(where: \.esTroncal) ?? filas.first!
        return TextosZona02e.t("barra.almacenamiento.libres", FormatoNumeros.bytes(principal.libreBytes))
    }

    var body: some View {
        SeccionPlegableBarra(titulo: TextosZona02e.t("barra.seccion.almacenamiento"), resumen: resumen, abierto: abierto,
                             accion: { vm.alternarSeccion("almacenamiento", todas: $0) }) {
            contenido
        }
    }

    @ViewBuilder
    private var contenido: some View {
        if instantanea.discoConectado == false, instantanea.almacenamientos == nil {
            TextoVacioBarra(texto: TextosZona02e.t("barra.almacenamiento.desconectado", NombreAlmacenamiento.genericoTitulo),
                            ayuda: TextosZona02e.t("barra.almacenamiento.biblioteca"))
        } else if instantanea.almacenamientos == nil {
            TextoVacioBarra(texto: TextosZona02e.t("barra.almacenamiento.sin-leer"))
        } else if filas.isEmpty {
            TextoVacioBarra(texto: TextosZona02e.t("barra.almacenamiento.vacio"),
                            ayuda: TextosZona02e.t("barra.almacenamiento.conectar"))
        } else {
            ForEach(filas) { almacenamiento in
                AlmacenamientoBarraVista.fila(vm: vm, almacenamiento: almacenamiento)
            }
        }
        HStack {
            Button(TextosZona02e.t("barra.subpanel.comprobar")) { vm.refrescarAhora() }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .help(TextosZona02e.t("barra.almacenamiento.comprobar-ayuda"))
                .accessibilityLabel(TextosZona02e.t("barra.almacenamiento.comprobar-accesible"))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }
}

// MARK: Actualizaciones y avisos

struct SeccionNovedadesBarra: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra
    let resumen: String

    private var abierto: Bool { vm.estaAbierta("novedades") }

    /// Hay algo nuevo que ver: «Más» lo dice sin abrirla.
    nonisolated static func hayAlgo(_ instantanea: InstantaneaBarra) -> Bool {
        instantanea.actualizandoMotores || !instantanea.motores.conActualizacion.isEmpty || !instantanea.detectados.isEmpty
    }

    /// Qué hay nuevo, sin contar los avisos: esos se leen arriba, uno a uno.
    nonisolated static func resumen(_ instantanea: InstantaneaBarra) -> String {
        if instantanea.actualizandoMotores { return TextosZona02e.t("barra.resumen.motor-actualizando") }
        var partes: [String] = []
        let nuevas = instantanea.motores.conActualizacion.count, detectados = instantanea.detectados.count
        if nuevas > 0 {
            partes.append(nuevas == 1 ? TextosZona02e.t("barra.resumen.motores.nuevo-uno")
                                      : TextosZona02e.t("barra.resumen.motores.nuevos", nuevas))
        }
        if detectados > 0 {
            partes.append(detectados == 1 ? TextosZona02e.t("barra.resumen.detectados.uno")
                                          : TextosZona02e.t("barra.resumen.detectados.varios", detectados))
        }
        if !partes.isEmpty { return partes.joined(separator: " · ") }
        // «Todo al día» solo se dice sabiéndolo.
        return switch instantanea.motores {
        case .leyendo: ""
        case .fallo: TextosZona02e.t("barra.comun.sin-lectura")
        case .lista: TextosZona02e.t("barra.resumen.todo-al-dia")
        }
    }

    var body: some View {
        SeccionPlegableBarra(titulo: TextosZona02e.t("barra.seccion.novedades"), resumen: resumen, abierto: abierto,
                             accion: { vm.alternarSeccion("novedades", todas: $0) }) {
            contenido
        }
    }

    @ViewBuilder
    private var contenido: some View {
        if instantanea.actualizandoMotores {
            ActualizandoMotoresBarra()
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        ForEach(instantanea.motores.conActualizacion) { FilaMotorBarra(vm: vm, motor: $0, enMarcha: false) }
        if !instantanea.detectados.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBarra(texto: TextosZona02e.t("barra.novedades.detectados"))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                ForEach(instantanea.detectados) { detectado in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(NombreModelo.visible(detectado.repo).nombre)
                                .font(DisenoBarra.lectura(11))
                                .foregroundStyle(DisenoBarra.texto)
                                .enteroBarra()
                                .help(detectado.repo)
                            Text(detectado.meta)
                                .font(DisenoBarra.mono(11))
                                .foregroundStyle(DisenoBarra.textoSecundario)
                                .monospacedDigit()
                                .enteroBarra()
                        }
                        Spacer(minLength: 4)
                        Button(TextosZona02e.t("barra.accion.activar-corto")) { vm.solicitar(.activar(detectado.repo)) }
                            .buttonStyle(EstiloBotonBarra(mini: true))
                            .aroFocoBarra()
                            .help(TextosZona02e.t("barra.novedades.activar-ayuda"))
                            .accessibilityLabel(TextosZona02e.t("barra.accion.activar", NombreModelo.presentable(detectado.repo)))
                        Button(TextosZona02e.t("barra.accion.ignorar-corto")) { vm.solicitar(.ignorar(detectado.repo)) }
                            .buttonStyle(EstiloBotonBarra(mini: true))
                            .aroFocoBarra()
                            .help(TextosZona02e.t("barra.novedades.no-proponer"))
                            .accessibilityLabel(TextosZona02e.t("barra.accion.ignorar", NombreModelo.presentable(detectado.repo)))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 5)
                    .overlay(alignment: .top) { ReglaBarra().opacity(0.6) }
                }
            }
        }
        if !Self.hayAlgo(instantanea) {
            switch instantanea.motores {
            case .leyendo: LeyendoBarra(texto: TextosZona02e.t("barra.subpanel.motores-leyendo"))
            case .fallo: FalloLecturaBarra(vm: vm, texto: TextosZona02e.t("barra.subpanel.motores-fallo"))
            case .lista: TextoVacioBarra(texto: TextosZona02e.t("barra.novedades.actualizado"),
                                         ayuda: TextosZona02e.t("barra.novedades.actualizado-ayuda"))
            }
        }
    }
}

// MARK: Actividad reciente

struct SeccionActividadRecienteBarra: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra
    let resumen: String

    private var abierto: Bool { vm.estaAbierta("actividadReciente") }
    private var historial: [AvisoBarra] { instantanea.historialAvisos }
    private var terminadas: [DescargaBarra] { instantanea.descargasTerminadas }
    private var total: Int { historial.count + terminadas.count }

    /// Cuándo fue lo último: cuántas cosas hay se ve al abrirla.
    nonisolated static func resumen(_ instantanea: InstantaneaBarra, ahora: Date = Date()) -> String {
        let fechas = instantanea.historialAvisos.map(\.fecha) + instantanea.descargasTerminadas.map { $0.actualizado ?? $0.creado }
        guard let ultima = fechas.compactMap(\.self).max() else { return TextosZona02e.t("barra.actividad.sin-actividad") }
        return FormatoBarra.horaRelativa(ultima, ahora: ahora)
    }

    var body: some View {
        SeccionPlegableBarra(titulo: TextosZona02e.t("barra.seccion.reciente"), resumen: resumen, abierto: abierto,
                             accion: { vm.alternarSeccion("actividadReciente", todas: $0) }) {
            contenido
        }
    }

    @ViewBuilder
    private var contenido: some View {
        if total == 0 {
            TextoVacioBarra(texto: TextosZona02e.t("barra.actividad.sin-reciente"),
                            ayuda: TextosZona02e.t("barra.actividad.reciente-ayuda"))
        } else {
            ForEach(historial) { aviso in
                FilaHistorialBarra(aviso: aviso)
            }
            if !historial.isEmpty && !terminadas.isEmpty {
                Text(TextosZona02e.t("barra.descarga.terminadas"))
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .padding(.horizontal, 16)
                    .padding(.top, 5)
            }
            ForEach(terminadas) { descarga in
                FilaActividadBarra(descarga: descarga)
            }
        }
    }
}

// MARK: Detalle de la memoria

/// Swap, presión y techo: lo que explica la línea del Mac a quien quiera saber más.
struct DetalleMemoriaBarra: View {
    let instantanea: InstantaneaBarra

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let presion = instantanea.presionMemoria { parrafo(Self.textoPresionExplicado(presion)) }
            if let techo = instantanea.paraModelosGib, techo > 0 {
                parrafo(TextosZona02e.t("barra.memoria.techo", FormatoNumeros.decimal(techo, fraccion: 0...0)))
            }
            if let textoSwap = Self.textoSwap(instantanea), let fraccionSwap = Self.fraccionSwap(instantanea) {
                MedidorBarra(cifra: textoSwap, fraccion: fraccionSwap, etiqueta: TextosZona02e.t("barra.memoria.swap"))
            }
        }
    }

    private func parrafo(_ texto: String) -> some View {
        Text(texto)
            .font(DisenoBarra.lectura(11))
            .foregroundStyle(DisenoBarra.textoCuerpo)
            .enteroBarra()
    }

    /// «0,4 / 8 GB» de swap; nil si no hay lectura de swap.
    nonisolated static func textoSwap(_ instantanea: InstantaneaBarra) -> String? {
        guard let usada = instantanea.swapUsadaGib, let total = instantanea.swapTotalGib,
              total > 0, usada.isFinite, usada >= 0 else { return nil }
        return "\(FormatoNumeros.decimal(usada, fraccion: 0...1)) / \(FormatoNumeros.gib(total))"
    }

    nonisolated static func fraccionSwap(_ instantanea: InstantaneaBarra) -> Double? {
        guard let usada = instantanea.swapUsadaGib, let total = instantanea.swapTotalGib, total > 0 else { return nil }
        return min(1, max(0, usada / total))
    }

    nonisolated static func textoPresionExplicado(_ nivel: Int) -> String {
        switch nivel {
        case 1: return TextosZona02e.t("barra.memoria.presion.holgura")
        case 2: return TextosZona02e.t("barra.memoria.presion.justita")
        case 4: return TextosZona02e.t("barra.memoria.presion.limite")
        default: return TextosZona02e.t("barra.memoria.presion.sin-lectura")
        }
    }
}

// MARK: Filas reutilizadas

struct FilaDescargaBarra: View {
    let vm: BarraVM
    let descarga: DescargaBarra

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(descarga.titulo)
                    .font(DisenoBarra.lectura(13))
                    .foregroundStyle(DisenoBarra.texto)
                    .enteroBarra()
                Spacer(minLength: 8)
                Text(porcentajeTexto)
                    .font(DisenoBarra.mono(13))
                    .foregroundStyle(colorEstado)
                    .monospacedDigit()
                    .enteroBarra()
            }
            if descarga.enCurso || descarga.pausada {
                BarraCapacidad(fraccion: descarga.fraccion,
                               tinte: descarga.pausada ? DisenoBarra.textoSecundario : DisenoBarra.enMarcha,
                               etiqueta: TextosZona02e.t("barra.descarga.etiqueta", descarga.titulo))
                    .padding(.top, 7)
            }
            HStack(spacing: 6) {
                Text(metaTexto)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .monospacedDigit()
                    .enteroBarra()
                Spacer(minLength: 4)
                if descarga.pendiente {
                    Button(TextosZona02e.t("barra.descarga.reintentar")) { vm.solicitar(.probarPendientes) }
                        .buttonStyle(EstiloBotonBarra(mini: true))
                        .aroFocoBarra()
                        .accessibilityLabel(TextosZona02e.t("barra.descarga.probar-accesible", descarga.titulo))
                } else if descarga.enCurso || descarga.pausada {
                    if descarga.pausada {
                        Button(TextosZona02e.t("barra.descarga.reanudar")) { vm.solicitar(.reanudarDescarga(descarga.id)) }
                            .buttonStyle(EstiloBotonBarra(mini: true))
                            .aroFocoBarra()
                            .accessibilityLabel(TextosZona02e.t("barra.descarga.reanudar-accesible", descarga.titulo))
                    } else if descarga.pausable {
                        Button(TextosZona02e.t("barra.descarga.pausar")) { vm.solicitar(.pausarDescarga(descarga.id)) }
                            .buttonStyle(EstiloBotonBarra(mini: true))
                            .aroFocoBarra()
                            .accessibilityLabel(TextosZona02e.t("barra.descarga.pausar-accesible", descarga.titulo))
                    }
                    Button(TextosZona02e.t("barra.descarga.cancelar")) { vm.solicitar(.cancelarDescarga(descarga.id)) }
                        .buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true))
                        .aroFocoBarra()
                        .accessibilityLabel(TextosZona02e.t("barra.descarga.cancelar-accesible", descarga.titulo))
                }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .help(ayuda)
    }

    /// Qué archivo es y a dónde va: a primera vista no ayuda a decidir nada.
    private var ayuda: String {
        [descarga.archivoTexto, descarga.destinoVisible(en: vm.instantanea?.almacenamientos, troncal: vm.nombreAlmacenamiento)]
            .compactMap(\.self).joined(separator: " · ")
    }

    private var estadoTexto: String {
        if descarga.pausada { return TextosZona02e.t("barra.descarga.estado.pausada") }
        if descarga.pendiente { return TextosZona02e.t("barra.descarga.estado.pendiente") }
        switch descarga.estado {
        case "en cola": return TextosZona02e.t("barra.descarga.estado.cola")
        case "preparando": return TextosZona02e.t("barra.descarga.estado.preparando")
        case "verificando": return TextosZona02e.t("barra.descarga.estado.verificando")
        case "probando": return TextosZona02e.t("barra.descarga.estado.probando")
        default: return TextosZona02e.t("barra.descarga.estado.descargando")
        }
    }

    private var colorEstado: Color {
        descarga.pausada || descarga.pendiente ? DisenoBarra.textoSecundario : DisenoBarra.texto
    }

    private var porcentajeTexto: String {
        if descarga.pendiente { return TextosZona02e.t("barra.descarga.sin-empezar") }
        guard let porcentaje = descarga.porcentaje else { return descarga.pausada ? TextosZona02e.t("barra.descarga.en-pausa") : "" }
        return descarga.pausada ? TextosZona02e.t("barra.descarga.porcentaje-pausa", porcentaje) : FormatoNumeros.porCiento("\(porcentaje)")
    }

    private var metaTexto: String {
        [estadoTexto, descarga.bytesTexto].compactMap(\.self).joined(separator: " · ")
    }
}

struct FilaHistorialBarra: View {
    let aviso: AvisoBarra

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(aviso.texto)
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(FormatoBarra.horaRelativa(aviso.fecha))
                .font(DisenoBarra.mono(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
                .fixedSize()
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02e.t("barra.aviso.accesible", aviso.texto, FormatoBarra.horaRelativa(aviso.fecha)))
    }
}

struct FilaActividadBarra: View {
    let descarga: DescargaBarra

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(descarga.titulo)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.texto)
                    .enteroBarra()
                Text(detalle)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(FormatoBarra.horaRelativa(descarga.actualizado ?? descarga.creado))
                .font(DisenoBarra.mono(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
                .fixedSize()
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02e.t("barra.descarga.detalle-accesible", descarga.titulo, detalle, FormatoBarra.horaRelativa(descarga.actualizado ?? descarga.creado)))
    }

    private var detalle: String {
        var partes: [String] = []
        switch descarga.estado {
        case "hecho": partes.append(descarga.mensaje ?? TextosZona02e.t("barra.descarga.terminada"))
        case "fallo": partes.append(descarga.mensaje ?? TextosZona02e.t("barra.descarga.fallo"))
        case "cancelado": partes.append(descarga.mensaje ?? TextosZona02e.t("barra.descarga.cancelada"))
        default: if let mensaje = descarga.mensaje { partes.append(mensaje) }
        }
        if let bytes = descarga.bytesTotal, bytes > 0 { partes.append(FormatoNumeros.bytes(bytes)) }
        return partes.joined(separator: " · ")
    }
}

/// Texto vacío con una línea de ayuda; mismo ritmo para todas las secciones.
struct TextoVacioBarra: View {
    let texto: String
    var ayuda: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(texto)
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.texto)
            if let ayuda, !ayuda.isEmpty {
                Text(ayuda)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
