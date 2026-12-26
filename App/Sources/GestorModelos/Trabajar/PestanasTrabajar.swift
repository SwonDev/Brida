//
//  PestanasTrabajar.swift — las sesiones abiertas, arriba y en una línea
//
//  Van arriba y no en otra columna: el terminal necesita el ancho. Las que no caben pasan a un menú que dice cuál espera.
//

import GestorModelosCore
import SwiftUI

/// Cuáles se ven y cuáles van al menú. La que se mira siempre se ve.
struct RepartoPestanas<Destino: Equatable>: Equatable {
    let visibles: [Destino]
    let resto: [Destino]

    init(_ sesiones: [Destino], activa: Destino?, ancho: CGFloat, minimo: CGFloat) {
        let caben = max(1, Int(ancho / minimo))
        guard sesiones.count > caben else {
            (visibles, resto) = (sesiones, [])
            return
        }
        var primeras = Array(sesiones.prefix(caben))
        if let activa, sesiones.contains(activa), !primeras.contains(activa) { primeras[caben - 1] = activa }
        visibles = primeras
        resto = sesiones.filter { !primeras.contains($0) }
    }
}

/// Lo que se perdería al cerrar una pestaña, si se perdería algo.
enum RiesgoAlCerrar: Equatable {
    case trabaja, noSeSabe, sinEnviar, noContesta

    init?(_ sesion: SesionTrabajar) {
        if sesion.alTerminarlo != nil {
            self = .noContesta
            return
        }
        if sesion.sinEnviar {
            self = .sinEnviar
            return
        }
        switch sesion.ocupacion {
        case .trabaja: self = .trabaja
        // Abriéndose por primera vez y sin encargo, todavía no hay conversación que cortar ni que seguir.
        case .noSeSabe where sesion.empezada: self = .noSeSabe
        case .noSeSabe, .nada: return nil
        }
    }

    var texto: String {
        switch self {
        case .trabaja: TextosZona02c.t("trabajar.cerrar.mensaje")
        case .noSeSabe: TextosZona02c.t("trabajar.cerrar.no-se-sabe")
        case .sinEnviar: TextosZona02c.t("trabajar.cerrar.sin-enviar")
        case .noContesta: TextosZona02c.t("trabajar.cerrar.no-contesta")
        }
    }

    var confirmar: String { self == .noContesta ? AccionSesion.terminar.titulo : TextosZona02c.t("trabajar.cerrar.confirmar") }
}

struct PestanasTrabajar: View {
    let almacen: AlmacenTrabajar
    let ventana: VentanaTrabajar
    let modelos: ModelosTrabajar
    @State private var ancho: CGFloat = 800
    @State private var porCerrar: PorCerrar?
    @State private var porLlamar: SesionTrabajar?

    private struct PorCerrar: Equatable {
        let id: UUID
        let titulo: String
        let riesgo: RiesgoAlCerrar
    }

    private static var minimo: CGFloat { Estilo.escalado(150) }
    private static var maximo: CGFloat { Estilo.escalado(230) }

    /// La primera que pide algo, sin contar la que ya se mira.
    static func queEspera(_ almacen: AlmacenTrabajar, en ventana: VentanaTrabajar, modelos: ModelosTrabajar) -> UUID? {
        almacen.esperan(modelos).first { $0 != ventana.sesion && $0 != ventana.tarea }
    }

    /// Para el menú, que vale para la ventana de delante. Sin sesiones no mira los modelos.
    static func queEspera(_ app: AlmacenApp) -> UUID? {
        guard let almacen = AlmacenTrabajar.compartido, !almacen.sinNada else { return nil }
        return queEspera(almacen, en: almacen.principal, modelos: VistaTrabajar.modelos(app))
    }

    private var elegida: DestinoTrabajar { almacen.destino(de: ventana) }

    var body: some View {
        let todos = almacen.destinos(en: ventana)
        let reparto = RepartoPestanas(todos.filter { $0 != .conjunto }, activa: elegida == .conjunto ? nil : elegida, ancho: ancho, minimo: Self.minimo)
        HStack(spacing: Estilo.espacioControl) {
            if todos.first == .conjunto { conjunto }
            HStack(spacing: Estilo.ficha.forma.radioControl > 0 ? Estilo.espacioMicro : 0) {
                ForEach(reparto.visibles, id: \.self) { destino in pestana(destino).frame(maxWidth: Self.maximo) }
                Spacer(minLength: 0)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
            if !reparto.resto.isEmpty { menu(reparto.resto) }
            Button { ventana.nueva() } label: {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(.masResultados).accessibilityHidden(true)
                    Text(TextosZona02c.t("trabajar.nueva"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(ventana.enBlanco && !ventana.borrador.escrito)
            .keyboardShortcut("t", modifiers: .command)
            .tooltipBrida(TextosZona02c.t("trabajar.nueva.pista"))
            .fixedSize()
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.bottom, Estilo.espacioControl)
        .dialogoBrida(TextosZona02c.t("trabajar.cerrar.titulo", NombreCorto.de(porCerrar?.titulo ?? "")),
                      isPresented: Binding(get: { porCerrar != nil }, set: { if !$0 { porCerrar = nil } }),
                      mensaje: porCerrar?.riesgo.texto ?? "",
                      confirmar: AccionDialogoBrida(titulo: porCerrar?.riesgo.confirmar ?? "", destructiva: true) {
                          guard let porCerrar else { return }
                          ventana.descartar(borrador: porCerrar.id)
                          almacen.guardarBorradores()
                          Task {
                              if porCerrar.riesgo == .noContesta {
                                  await almacen.terminarALaFuerza(porCerrar.id, cerrando: true, en: ventana)
                              } else {
                                  await almacen.cerrar(porCerrar.id, en: ventana)
                              }
                          }
                      })
        .hojaBrida(item: $porLlamar, titulo: TextosZona02c.t("trabajar.nombre.titulo")) { sesion in
            NombreSesionVista(sesion: sesion, almacen: almacen)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("trabajar.pestanas"))
    }

    /// La primera, que no se cierra: todas las tareas, con cuántas quedan.
    private var conjunto: some View {
        let cuantas = almacen.tareas?.enMarcha ?? 0, elegida = elegida == .conjunto
        return Button { ventana.mirarTareas() } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.vistaLista).accessibilityHidden(true)
                Text(cuantas > 0 ? TextosTareas.t("pestana.tareas-n", FormatoNumeros.entero(cuantas)) : TextosTareas.t("pestana.tareas")).font(Estilo.mono(12))
            }
            .foregroundStyle(elegida ? Estilo.textoElegido() : Estilo.textoEnfasis)
            .padding(.horizontal, Estilo.espacioGrupo)
            .frame(minHeight: Estilo.altoControl)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .fondoElegido(elegida, reposo: .clear)
        .overlay { Estilo.forma(.control).strokeBorder(elegida ? Color.clear : Estilo.linea, lineWidth: Estilo.grosorLinea).allowsHitTesting(false) }
        .fixedSize()
        .accessibilityLabel(TextosTareas.t("pestana.leida", FormatoNumeros.entero(cuantas), FormatoNumeros.entero(almacen.tareas?.esperan.count ?? 0)))
        .accessibilityAddTraits(elegida ? .isSelected : [])
    }

    @ViewBuilder
    private func pestana(_ destino: DestinoTrabajar) -> some View {
        switch destino {
        case .conjunto: EmptyView()
        case .tarea(let id):
            if let tarea = almacen.enCola?.tarea(id) {
                PestanaSesion(titulo: tarea.titulo, aviso: aviso(tarea), elegida: destino == elegida, sinVer: false,
                              mirar: { ventana.mirar(tarea: id) }, cerrar: { ventana.dejar(tarea: id) })
            }
        case .sesion(let id), .borrador(let id): deSesion(id, elegida: destino == elegida)
        }
    }

    private func aviso(_ tarea: TareaBrida) -> AvisoSesion {
        let estado = PresentacionTareas.estado(tarea, entre: almacen.enCola?.tareas ?? [], nombre: modelos.nombre)
        let tono: AvisoSesion.Tono = switch estado.tono {
        case .neutro: .neutro
        case .enCurso: .enCurso
        case .espera: .espera
        case .bien: .bien
        case .error: .error
        }
        return AvisoSesion(estado.titulo, estado.detalle ?? "", tono: tono)
    }

    @ViewBuilder
    private func deSesion(_ id: UUID, elegida: Bool) -> some View {
        if let sesion = almacen.sesion(id) {
            let titulo = almacen.titulo(sesion.datos)
            PestanaSesion(titulo: titulo, aviso: aviso(sesion), elegida: elegida, sinVer: sesion.sinVer,
                          mirar: { ventana.mirar(id) }, cerrar: {
                              if let riesgo = RiesgoAlCerrar(sesion) {
                                  porCerrar = PorCerrar(id: id, titulo: titulo, riesgo: riesgo)
                              } else {
                                  Task { await almacen.cerrar(id, en: ventana) }
                              }
                          })
                .menuContextualBrida([AccionMenuBrida(titulo: TextosZona02c.t("trabajar.nombre.poner")) { porLlamar = sesion }])
        } else if let borrador = ventana.enPestana.first(where: { $0.id == id }) {
            let titulo = titulo(borrador)
            PestanaSesion(titulo: titulo, aviso: AvisoSesion(TextosZona02c.t("trabajar.borrador.estado"), ""), elegida: elegida, sinVer: false,
                          mirar: { ventana.mirar(borrador: id) }, cerrar: {
                              if borrador.escrito {
                                  porCerrar = PorCerrar(id: id, titulo: titulo, riesgo: .sinEnviar)
                              } else {
                                  ventana.descartar(borrador: id)
                              }
                          })
        }
    }

    /// El principio de lo que hay escrito: es lo que distingue a uno de otro.
    private func titulo(_ borrador: BorradorTrabajar) -> String {
        borrador.esperaLaCarpeta ? TextosTareas.t("pestana.en-espera", NombreCorto.de(borrador.encargo.split(whereSeparator: \.isWhitespace).joined(separator: " "), letras: 30))
            : borrador.escrito ? NombreCorto.de(borrador.encargo.split(whereSeparator: \.isWhitespace).joined(separator: " "), letras: 40)
            : TextosZona02c.t("trabajar.borrador")
    }

    private func aviso(_ sesion: SesionTrabajar) -> AvisoSesion {
        AvisoSesion(sesion.situacion(modelos), modelo: modelos.nombre(sesion.datos.modelo), programa: sesion.datos.con, seAbrio: sesion.superficie != nil, sePuedeSeguir: sesion.sePuedeSeguir,
                    sinContacto: sesion.porEnganchar, soloTerminarlo: sesion.alTerminarlo != nil)
    }

    private func menu(_ resto: [DestinoTrabajar]) -> some View {
        let sesiones = resto.compactMap { if case .sesion(let id) = $0 { almacen.sesion(id) } else { nil } }, reclaman = Set(almacen.reclaman(modelos).map(\.id))
        let tareas = resto.compactMap { if case .tarea(let id) = $0 { almacen.enCola?.tarea(id) } else { nil } }
        // Las que piden algo, primero.
        let ordenadas = sesiones.filter { reclaman.contains($0.id) } + sesiones.filter { !reclaman.contains($0.id) }
        return MenuAccionesBrida(TextosZona02c.t("trabajar.pestana.mas", String(resto.count)), acciones: tareas.map { tarea in
            AccionMenuBrida(titulo: "\(NombreCorto.de(tarea.titulo, letras: 40)): \(aviso(tarea).titulo)") { ventana.mirar(tarea: tarea.id) }
        } + ordenadas.map { sesion in
            AccionMenuBrida(titulo: "\(NombreCorto.de(almacen.titulo(sesion.datos), letras: 40)): \(aviso(sesion).titulo)") { ventana.mirar(sesion.id) }
        } + ventana.enPestana.filter { resto.contains(.borrador($0.id)) }.map { borrador in
            AccionMenuBrida(titulo: titulo(borrador)) { ventana.mirar(borrador: borrador.id) }
        }, alinearMenuDerecha: true)
        .fixedSize()
    }
}

/// Ponerle nombre a una sesión, que es lo único que distingue de verdad a dos en la misma carpeta.
struct NombreSesionVista: View {
    let sesion: SesionTrabajar
    let almacen: AlmacenTrabajar
    @State private var nombre = ""
    @Environment(\.cerrarBrida) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            CampoTextoBrida(TextosZona02c.t("trabajar.nombre.campo"), texto: $nombre).onSubmit(guardar)
            Text(TextosZona02c.t("trabajar.nombre.pista")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar")) { dismiss() }.buttonStyle(.bridaSecundario).keyboardShortcut(.cancelAction)
                Button(TextosZona02c.t("trabajar.nombre.guardar"), action: guardar).buttonStyle(.bridaPrimario).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 360, idealWidth: 420)
        .onAppear { nombre = sesion.datos.nombre ?? "" }
    }

    private func guardar() {
        almacen.llamar(sesion.id, nombre)
        dismiss()
    }
}

private struct PestanaSesion: View {
    let titulo: String
    let aviso: AvisoSesion
    let elegida: Bool
    let sinVer: Bool
    let mirar: () -> Void
    let cerrar: () -> Void
    @State private var encima = false

    /// En la elegida, el icono va en el color del texto: su forma ya dice el estado.
    private var tinta: Color { elegida ? Estilo.textoElegido() : Estilo.textoEnfasis }
    private var icono: IconoBrida? { aviso.tono == .bien && !sinVer ? nil : aviso.icono }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: mirar) {
                HStack(spacing: Estilo.espacioControl) {
                    if let icono { IconoPixel(icono).foregroundStyle(elegida ? tinta : aviso.color).accessibilityHidden(true) }
                    Text(titulo).font(Estilo.mono(12)).foregroundStyle(tinta).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.leading, Estilo.espacioGrupo)
                .frame(maxWidth: .infinity, minHeight: Estilo.altoControl)
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .tooltipBrida(titulo)
            .accessibilityLabel("\(titulo), \(aviso.titulo)")
            .accessibilityAddTraits(elegida ? .isSelected : [])
            botonCerrar
        }
        .fondoElegido(elegida, reposo: encima ? Estilo.rellenoHover : .clear)
        .overlay { Estilo.forma(.control).strokeBorder(elegida ? Color.clear : Estilo.linea, lineWidth: Estilo.grosorLinea).allowsHitTesting(false) }
        .onHover { encima = $0 }
    }

    @ViewBuilder
    private var botonCerrar: some View {
        let boton = Button(action: cerrar) {
            IconoPixel(.cerrar).foregroundStyle(elegida ? tinta : Estilo.textoSecundario)
                .frame(width: Estilo.altoControl, height: Estilo.altoControl)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(TextosZona02c.t("trabajar.pestana.cerrar", titulo))
        .tooltipBrida(TextosZona02c.t("trabajar.pestana.cerrar.pista"))
        if elegida { boton.keyboardShortcut("w", modifiers: [.command, .shift]) } else { boton }
    }
}
