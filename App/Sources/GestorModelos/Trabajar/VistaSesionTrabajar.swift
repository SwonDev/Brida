//
//  VistaSesionTrabajar.swift — una sesión: con qué trabaja, su terminal y la franja que dice cómo va
//

import GestorModelosCore
import MotorTerminal
import SwiftUI

struct VistaSesionTrabajar: View {
    let almacen: AlmacenTrabajar
    let ventana: VentanaTrabajar
    let sesion: SesionTrabajar
    let modelos: ModelosTrabajar
    var falloEncendido: FalloEncendido?
    let acciones: AccionesTrabajar
    /// La de una tarea: con qué trabaja y cómo va lo dice la pantalla de la tarea.
    var soloTerminal = false
    /// Cada vez que cambia, el teclado va al terminal.
    var vecesEnfocar = 0
    @State private var vista = UUID()
    @State private var conTeclado = false
    @State private var porCambiar: Cambio?
    @State private var poniendoNombre = false
    @State private var buscando = false
    /// Cada vez que se pide buscar, el teclado va al cuadro.
    @State private var vecesBuscar = 0
    /// El reloj de la franja, que solo anda mientras dice cuánto lleva.
    @State private var ahora = Date()
    /// El modelo que ya se ha pedido encender por adelantado en esta visita.
    @State private var adelantado: String?

    /// Cuando su programa ya ha acabado: se puede leer, pero no parece que siga trabajando.
    private static let opacidadAcabado = 0.6

    /// Lo que se ha pedido con el programa abierto sin que cuente qué hace.
    private enum Cambio: Equatable {
        case modelo(String), pregunta(Bool)
    }

    private var situacion: SituacionSesion { sesion.situacion(modelos) }
    private var porAdelantar: String? {
        guard !soloTerminal, situacion == .libre(encendido: false), let modelo = modelos.paraAdelantar(sesion.datos.modelo),
              acciones.precalentar != nil, adelantado != modelo else { return nil }
        return modelo
    }
    /// El terminal solo se monta en la pantalla que lo tiene. Mientras no sea de ninguna, tampoco aquí: dos ventanas a la vez se
    /// lo quitarían una a otra.
    private var esAqui: Bool { sesion.pantalla?.vista == vista }
    private var ocupada: Bool { [.abriendo, .cerrando].contains(sesion.vida) || sesion.ocupacion == .trabaja }
    private var titulo: String { almacen.titulo(sesion.datos) }

    /// En los estilos de esquinas redondas el terminal es una pieza más, con su aire; en los demás va de borde a borde.
    private var redondeo: CGFloat { AspectoMotor.radioDePanel }
    private var esquinas: RoundedRectangle { RoundedRectangle(cornerRadius: redondeo, style: .continuous) }

    private var aviso: AvisoSesion {
        let aviso = AvisoSesion(situacion, modelo: modelos.nombre(sesion.datos.modelo), programa: sesion.datos.con,
                                pendiente: sesion.modeloPendiente.map(modelos.nombre), seAbrio: sesion.superficie != nil, sePuedeSeguir: sesion.sePuedeSeguir,
                                sinContacto: sesion.porEnganchar, soloTerminarlo: sesion.alTerminarlo != nil, ahora: ahora)
        guard let falloEncendido, falloEncendido.modelo == sesion.datos.modelo else { return aviso }
        return switch situacion {
        case .sinSitio, .modeloFallo: aviso.conFallo(falloEncendido.motivo)
        default: aviso
        }
    }

    var body: some View {
        let aviso = aviso
        VStack(spacing: 0) {
            if !soloTerminal {
                contexto
                if redondeo == 0 { ReglaBrida() }
            }
            cuerpo.frame(maxWidth: .infinity, maxHeight: .infinity)
                // También sin terminal que enseñar: si se ha perdido el contacto, el agente sigue esperando la respuesta.
                .overlay(alignment: .bottom) { if esAqui, let permiso = sesion.permisos.first { TarjetaPermisoBrida(permiso: permiso).id(permiso.id) } }
                .background(Estilo.superficie, in: esquinas)
                .overlay { if redondeo > 0 { esquinas.strokeBorder(Estilo.linea, lineWidth: Estilo.grosorLinea).allowsHitTesting(false) } }
                .overlay { if conTeclado, esAqui, sesion.superficie != nil { esquinas.strokeBorder(Estilo.acento, lineWidth: Estilo.grosorFoco).allowsHitTesting(false) } }
                .padding(.horizontal, redondeo > 0 ? Estilo.espacioGrupo : 0)
                .padding(.bottom, redondeo > 0 ? Estilo.espacioControl : 0)
            if !soloTerminal {
                if redondeo == 0 { ReglaBrida() }
                FranjaSesion(aviso: aviso, modelos: modelos, modelo: sesion.datos.modelo, conTeclado: conTeclado, hacer: hacer) { cambiar(.modelo($0)) }
            }
        }
        .task(id: situacion.cuentaElTiempo) {
            guard situacion.cuentaElTiempo else { return }
            repeat {
                ahora = Date()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            } while true
        }
        // Volver a una sesión es ir a pedirle algo: su modelo se va encendiendo. Una vez por visita, para no pelearse con quien lo apague.
        .task(id: porAdelantar) {
            guard let porAdelantar else { return }
            adelantado = porAdelantar
            acciones.precalentar?(porAdelantar)
        }
        .onChange(of: vecesEnfocar) { sesion.superficie?.enfocar() }
        // Se la queda si está libre o si la tiene esta misma ventana, que se está rehaciendo.
        .onChange(of: sesion.pantalla, initial: true) { _, actual in if actual == nil || actual?.ventana == ventana.id { traer() } }
        .onDisappear { sesion.soltar(vista: vista) }
        // Quien no ve la franja se entera igual, tenga el teclado donde lo tenga.
        .onChange(of: aviso.loQueSeDice) { if esAqui, !soloTerminal { AccessibilityNotification.Announcement(aviso.hablado).post() } }
        .dialogoBrida(TextosZona02c.t("trabajar.cambiar.titulo"), isPresented: Binding(get: { porCambiar != nil }, set: { if !$0 { porCambiar = nil } }),
                      mensaje: TextosZona02c.t("trabajar.cambiar.no-se-sabe"),
                      confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("trabajar.cambiar.confirmar"), destructiva: true) {
                          if let porCambiar { aplicar(porCambiar, aunqueCorte: true) }
                      })
        .hojaBrida(isPresented: Binding(get: { esAqui && sesion.porCopiar != nil }, set: { if !$0 { sesion.copiaDecidida() } })) {
            PermisoPortapapelesTerminal(sesion.porCopiar ?? "") { permitido in
                sesion.copiaDecidida()
                guard let permitido else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(permitido, forType: .string)
            }
        }
        .hojaBrida(isPresented: $poniendoNombre, titulo: TextosZona02c.t("trabajar.nombre.titulo")) {
            NombreSesionVista(sesion: sesion, almacen: almacen)
        }
    }

    private func traer() {
        guard !esAqui else { return }
        sesion.ensenar(en: PantallaTrabajar(vista: vista, ventana: ventana.id, nombre: ventana.nombre))
        almacen.avisar(.yaNo(sesion.id))
    }

    private func cambiar(_ cambio: Cambio) {
        if sesion.ocupacion == .noSeSabe { porCambiar = cambio } else { aplicar(cambio) }
    }

    private func aplicar(_ cambio: Cambio, aunqueCorte: Bool = false) {
        Task {
            switch cambio {
            case let .modelo(modelo): await almacen.cambiarModelo(sesion.id, a: modelo, aunqueCorte: aunqueCorte)
            case let .pregunta(pregunta): await almacen.cambiarPregunta(sesion.id, a: pregunta, aunqueCorte: aunqueCorte)
            }
        }
    }

    // MARK: Con qué trabaja

    private var contexto: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            mandos
            if !sesion.datos.pregunta {
                Text(sesion.datos.deCuenta ? TextosTareas.t("cuenta.sin-preguntar", sesion.datos.con.nombre) : TextosZona02c.t("trabajar.preguntar.sin")).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if sesion.ajustesAparte {
                Text(TextosZona02c.t("trabajar.preguntar.ajustes-aparte")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var mandos: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            MenuAccionesBrida(TextosZona02c.t("trabajar.carpeta", NombreCorto.de(URL(filePath: sesion.datos.carpeta).lastPathComponent)), acciones: [
                AccionMenuBrida(titulo: TextosZona02c.t("trabajar.carpeta.finder")) { hacer(.verCarpeta) },
                AccionMenuBrida(titulo: TextosZona02c.t("trabajar.carpeta.copiar")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(sesion.datos.carpeta, forType: .string)
                },
                AccionMenuBrida(titulo: TextosZona02c.t("trabajar.carpeta.nueva-aqui")) {
                    ventana.nueva()
                    ventana.borrador.elegir(carpeta: URL(filePath: sesion.datos.carpeta, directoryHint: .isDirectory))
                },
                AccionMenuBrida(titulo: TextosZona02c.t("trabajar.nombre.poner")) { poniendoNombre = true },
            ])
            .tooltipBrida(almacen.carpetas.visible(sesion.datos.carpeta))
            if sesion.datos.deCuenta {
                Text(TextosTareas.t("cuenta.menu", sesion.datos.con.nombre)).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).frame(minHeight: Estilo.altoControl)
                    .tooltipBrida(TextosTareas.t("cuenta.aviso", sesion.datos.con.nombre))
            } else {
                menuModelo
            }
            InterruptorBrida(TextosZona02c.t("trabajar.preguntar"), activo: Binding(
                get: { sesion.datos.pregunta },
                set: { cambiar(.pregunta($0)) }))
                .disabled(ocupada)
                .tooltipBrida(TextosZona02c.t(ocupada ? "trabajar.preguntar.trabajando" : "trabajar.preguntar.pista"))
            if esAqui, sesion.superficie != nil {
                // Solo el icono: con su nombre no cabía en la fila de la ventana mínima y le quitaba otra al terminal.
                Button {
                    buscando = true
                    vecesBuscar += 1
                } label: {
                    IconoPixel(.buscar)
                }
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut("f", modifiers: .command)
                .tooltipBrida(TextosZona02c.t("trabajar.buscar.pista"))
                .accessibilityLabel(TextosZona02c.t("motor-terminal.buscar.indicacion"))
            }
        }
    }

    private var menuModelo: some View {
        MenuAccionesBrida(TextosZona02c.t("trabajar.modelo", sesion.datos.modelo.isEmpty ? TextosZona02c.t("trabajar.modelo.no-se-sabe")
                                             : NombreCorto.de(modelos.nombre(sesion.datos.modelo))), acciones: modelos.map { otro in
            AccionMenuBrida(titulo: otro.nombre, marcada: otro.id == sesion.modeloPendiente ?? sesion.datos.modelo) {
                cambiar(.modelo(otro.id))
            }
        })
        .disabled([.abriendo, .cerrando].contains(sesion.vida) || modelos.isEmpty)
    }

    // MARK: El terminal

    @ViewBuilder
    private var cuerpo: some View {
        if let pantalla = sesion.pantalla, !esAqui {
            EstadoSinDatos(titulo: TextosZona02c.t("trabajar.otra-ventana", pantalla.nombre), causa: TextosZona02c.t("trabajar.otra-ventana.detalle"),
                           esError: false, accion: TextosZona02c.t("trabajar.otra-ventana.traer")) { traer() }
                .centrado()
        } else if sesion.vida == .abriendo {
            pasos
        } else if esAqui, let superficie = sesion.superficie {
            AnfitrionTerminal(superficie: superficie, redondeo: redondeo, conTeclado: $conTeclado)
                .opacity(sesion.vida == .abierto ? 1 : Self.opacidadAcabado)
                .id(ObjectIdentifier(superficie))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(TextosZona02c.t("trabajar.terminal.accesible", titulo).nombrando(sesion.datos.con))
                .overlay(alignment: .topTrailing) {
                    if buscando {
                        BarraBuscarTerminal(buscar: { superficie.buscar($0, paso: $1) }, cerrar: { buscando = false }, vecesPedida: vecesBuscar,
                                            tecladoEnTerminal: conTeclado)
                            .padding(Estilo.espacioControl)
                    }
                }
                // Cuando la barra ya no está: al quitarse, su cuadro se lleva el teclado que tuviera.
                .onChange(of: buscando) { if !buscando { DispatchQueue.main.async { superficie.enfocar() } } }
        } else if sesion.sePuedeReescribir, let encargo = sesion.encargo {
            loEscrito(encargo)
        } else {
            Color.clear
        }
    }

    /// No se ha podido abrir: lo escrito se ve y se puede llevar a otra carpeta o a otro modelo.
    private func loEscrito(_ encargo: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02c.t("trabajar.escrito")).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
            // Solo se enseña el principio: medir un texto enorme pararía la ventana. Al volver a escribirlo está entero.
            Text(encargo.prefix(1_500)).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).lineLimit(8)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Estilo.espacioGrupo)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Estilo.relleno, in: Estilo.forma(.control))
            Text(TextosZona02c.t("trabajar.escrito.detalle")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02c.t("trabajar.escrito.volver")) { Task { await almacen.reescribir(sesion.id, en: ventana) } }
                .buttonStyle(.bridaSecundario)
        }
        .frame(maxWidth: 560)
        .padding(Estilo.espacioMargen)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Mientras se abre se ve qué se está haciendo, no un hueco negro.
    private var pasos: some View {
        let modelo = modelos.con(sesion.datos.modelo)
        let como = modelo?.carga.estaCargado == true ? "encendido" : modelo?.carga.enCurso == true ? "cargando" : "apagado"
        let claveModelo = "trabajar.paso.modelo." + como
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                FilaClaveValor(TextosZona02c.t("trabajar.paso.carpeta"), almacen.carpetas.visible(sesion.datos.carpeta))
                ReglaBrida()
                FilaClaveValor(TextosZona02c.t("trabajar.paso.programa"), TextosZona02c.t("trabajar.paso.programa.abriendo").nombrando(sesion.datos.con))
                ReglaBrida()
                if sesion.datos.deCuenta {
                    FilaClaveValor(TextosTareas.t("ficha.programa"), TextosTareas.t("ficha.programa.cuenta", sesion.datos.con.nombre))
                } else {
                    FilaClaveValor(TextosZona02c.t("trabajar.paso.modelo"), TextosZona02c.t(claveModelo, modelos.nombre(sesion.datos.modelo)))
                }
            }
            .padding(.vertical, Estilo.espacioMicro)
        }
        .frame(maxWidth: 560)
        .padding(Estilo.espacioMargen)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func hacer(_ accion: AccionSesion) {
        switch accion {
        case .contestar: sesion.superficie?.enfocar()
        case .interrumpir: sesion.superficie?.interrumpir()
        case .seguir, .reintentar: Task { await almacen.reabrir(sesion.id) }
        case .encender, .hacerSitio: acciones.encender(sesion.datos.modelo)
        case .verCarpeta: acciones.abrirEnFinder(URL(filePath: sesion.datos.carpeta, directoryHint: .isDirectory))
        case .terminar: Task { await almacen.terminarALaFuerza(sesion.id, en: ventana) }
        case .elegirModelo: break   // lo lleva su propio menú
        }
    }
}
