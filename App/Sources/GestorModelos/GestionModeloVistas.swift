//
//  GestionModeloVistas.swift — hoja de impacto, progreso, bloque de la ficha y chip
//
//  La hoja enseña el impacto completo antes de confirmar: lo que se libera o copia,
//  lo que se conserva porque lo usa otro modelo o revisión, los motores, harnesses
//  y configuraciones que lo nombran, lo que queda fuera de la biblioteca y qué lo
//  impide. El borrado definitivo exige escribir el identificador exacto.
//

import AppKit
import GestorModelosCore
import SwiftUI

// MARK: - Hoja de confirmación

struct HojaGestionModelo: View {
    let solicitud: SolicitudGestionModelo
    let gestion: AlmacenGestion
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @Environment(\.cerrarBrida) private var cerrar
    @State private var nombreEscrito = ""

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    private var impacto: ImpactoGestion { solicitud.impacto }
    private var definitivo: Bool { solicitud.operacion == .eliminar && solicitud.modo == .definitivo }
    private var nombreCoincide: Bool { !definitivo || nombreEscrito == solicitud.modeloId }
    private var puedeConfirmar: Bool { impacto.sePuedeConfirmar && nombreCoincide && !gestion.ocupado }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(AlmacenGestion.titulo(solicitud.operacion, nombre: solicitud.nombre))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
                .accessibilityAddTraits(.isHeader)
            Text(resumen)
                .font(Estilo.mono(15)).foregroundStyle(Estilo.texto)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if solicitud.operacion == .eliminar && impacto.bloqueos.isEmpty {
                SelectorBrida(opciones: [(ModoEliminarGestion.papelera, TextosZona02b.texto("zona02b.gestionmodelovistasswift.001")),
                                         (ModoEliminarGestion.definitivo, TextosZona02b.texto("zona02b.gestionmodelovistasswift.002"))],
                              seleccion: Binding(get: { solicitud.modo ?? .papelera },
                                                 set: { modo in Task { await gestion.cambiarModo(modo) } }),
                              etiquetaAccesible: TextosZona02b.texto("zona02b.gestionmodelovistasswift.003"))
                Text(definitivo
                     ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.004")
                     : TextosZona02b.texto("zona02b.gestionmodelovistasswift.005"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !impacto.bloqueos.isEmpty { bloqueos }
            ReglaBrida()
            detalle
            if definitivo && impacto.sePuedeConfirmar { campoNombre }
            botones
        }
        .padding(Estilo.espacioSeccion)
        .frame(width: 560, alignment: .leading)
    }

    private var resumen: String {
        let total = FormatoNumeros.bytes(siSeSabe: impacto.bytesTotal)
        if !impacto.bloqueos.isEmpty {
            return TextosZona02b.texto("zona02b.gestionmodelovistasswift.006", [String(describing: (verbo)), String(describing: (total))])
        }
        switch solicitud.operacion {
        case .eliminar:
            let liberables = impacto.bytesLiberables ?? 0
            let archivos = FormatoNumeros.archivos(impacto.archivosN ?? 0)
            return liberables == 0
                ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.007", [String(describing: (total)), String(describing: (archivos))])
                : TextosZona02b.texto("zona02b.gestionmodelovistasswift.008", [String(describing: (FormatoNumeros.bytes(liberables))), String(describing: (total)), String(describing: (archivos))])
        case .respaldar:
            return TextosZona02b.texto("zona02b.gestionmodelovistasswift.009", [String(describing: (total)), String(describing: (nombreCarpeta(impacto.destino?.ruta)))])
        case .mover:
            return TextosZona02b.texto("zona02b.gestionmodelovistasswift.010", [String(describing: (total)), String(describing: (nombreCarpeta(impacto.destino?.ruta)))])
        case .restaurar:
            return TextosZona02b.texto("zona02b.gestionmodelovistasswift.011", [String(describing: (NombreModelo.presentable(impacto.id))), String(describing: (total)), String(describing: (FormatoNumeros.archivos(impacto.archivosN ?? 0)))])
        default:
            return total
        }
    }

    private var verbo: String {
        switch solicitud.operacion {
        case .eliminar: return "eliminar"
        case .respaldar: return "respaldar"
        case .mover: return "mover"
        case .restaurar: return "restaurar"
        default: return "aplicar"
        }
    }

    private func nombreCarpeta(_ ruta: String?) -> String {
        ruta.map { URL(fileURLWithPath: $0).lastPathComponent } ?? TextosZona02b.texto("zona02b.gestionmodelovistasswift.012")
    }

    private var bloqueos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            InsigniaBrida(TextosZona02b.texto("zona02b.gestionmodelovistasswift.013"), tono: .error)
            ForEach(impacto.bloqueos) { bloqueo in
                Text(bloqueo.mensaje ?? TextosZona02b.texto("zona02b.gestionmodelovistasswift.014"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02b.texto("zona02b.gestionmodelovistasswift.015")
            + impacto.bloqueos.map { $0.mensaje ?? TextosZona02b.texto("zona02b.gestionmodelovistasswift.014") }.joined(separator: ". "))
    }

    @ViewBuilder
    private var detalle: some View {
        let ancho: CGFloat = 132
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let destino = impacto.destino {
                FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.016"), destino.paquete ?? destino.ruta, anchoClave: ancho)
                if let libre = destino.libre {
                    FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.017"), FormatoNumeros.bytes(libre), anchoClave: ancho)
                }
                if let necesario = destino.necesario {
                    let pendiente = max(0, (impacto.bytesTotal ?? 0) - (destino.yaCopiado ?? 0))
                    FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.018"), TextosZona02b.texto("zona02b.gestionmodelovistasswift.019", [FormatoNumeros.bytes(pendiente), FormatoNumeros.bytes(max(0, necesario - pendiente))]),
                                   anchoClave: ancho)
                }
                if destino.reanuda == true, let hecho = destino.yaCopiado {
                    FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.020"),TextosZona02b.texto("zona02b.gestionmodelovistasswift.021", [String(describing: (FormatoNumeros.bytes(hecho)))]),
                                   anchoClave: ancho)
                }
                if let mismo = destino.mismoVolumen {
                    FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.022"), mismo ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.023")
                                                   : TextosZona02b.texto("zona02b.gestionmodelovistasswift.024"),
                                   anchoClave: ancho)
                }
            }
            if solicitud.operacion == .eliminar {
                FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.025"), conserva, anchoClave: ancho)
            }
            if let c = impacto.consumidores {
                FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.026"), lista(c.motores), anchoClave: ancho)
                FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.027"), lista(c.harnesses, vacio: TextosZona02b.texto("zona02b.gestionmodelovistasswift.028")), anchoClave: ancho)
                FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.029"), lista(c.configuraciones), anchoClave: ancho)
                // En «Eliminar», «Conserva» ya nombra a quién usa los archivos compartidos.
                if !c.modelos.isEmpty, solicitud.operacion != .eliminar {
                    FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.030"), lista(c.modelos), anchoClave: ancho)
                }
            }
            if let fuera = impacto.excluidas, !fuera.isEmpty {
                FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.031"), fuera.map { "\($0.campo): \(motivo($0.motivo))" }
                    .joined(separator: " · "), anchoClave: ancho)
            }
        }
    }

    private var conserva: String {
        let compartidos = impacto.compartidos ?? []
        guard !compartidos.isEmpty else { return TextosZona02b.texto("zona02b.gestionmodelovistasswift.032") }
        let bytes = compartidos.reduce(Int64(0)) { $0 + $1.bytes }
        let con = Set(compartidos.flatMap(\.con)).sorted().joined(separator: ", ")
        return TextosZona02b.texto("zona02b.gestionmodelovistasswift.033", [String(describing: (FormatoNumeros.archivos(compartidos.count))), String(describing: (FormatoNumeros.bytes(bytes))), String(describing: (con))])
    }

    private func lista(_ valores: [String], vacio: String = TextosZona02b.texto("zona02b.gestionmodelovistasswift.034")) -> String {
        valores.isEmpty ? vacio : valores.joined(separator: ", ")
    }

    private func motivo(_ codigo: String) -> String {
        switch codigo {
        case "externa": return TextosZona02b.texto("zona02b.gestionmodelo.fuera", [almacenamiento.de])
        case "ajena": return TextosZona02b.texto("zona02b.gestionmodelovistasswift.035")
        case "ausente": return TextosZona02b.texto("zona02b.gestionmodelovistasswift.036")
        case "estructural": return TextosZona02b.texto("zona02b.gestionmodelovistasswift.037")
        default: return TextosZona02b.texto("zona02b.gestionmodelovistasswift.038")
        }
    }

    private var campoNombre: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02b.texto("zona02b.gestionmodelovistasswift.039", [String(describing: (solicitud.modeloId ?? ""))]))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            CampoTextoBrida(TextosZona02b.texto("zona02b.gestionmodelovistasswift.040"), texto: $nombreEscrito)
                .accessibilityLabel(TextosZona02b.texto("zona02b.gestionmodelovistasswift.041"))
        }
    }

    private var botones: some View {
        HStack(spacing: Estilo.espacioControl) {
            if gestion.ocupado {
                Text(TextosZona02b.texto("zona02b.gestionmodelovistasswift.042")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            Spacer(minLength: 0)
            Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.043")) { cerrar() }
                .keyboardShortcut(.cancelAction)
            Button(textoConfirmar) {
                Task { await gestion.confirmar(solicitud, nombreEscrito: nombreEscrito) }
            }
            .buttonStyle(EstiloBotonBrida(tipo: solicitud.operacion == .eliminar ? .destructivo : .primario))
            .retornoConfirma(salvoSi: solicitud.operacion == .eliminar)
            .disabled(!puedeConfirmar)
            .accessibilityHint(puedeConfirmar ? "" : TextosZona02b.texto("zona02b.gestionmodelovistasswift.044"))
        }
    }

    private var textoConfirmar: String {
        switch solicitud.operacion {
        case .eliminar: return definitivo ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.002") : TextosZona02b.texto("zona02b.gestionmodelovistasswift.001")
        case .respaldar: return TextosZona02b.texto("zona02b.gestionmodelovistasswift.045")
        case .mover: return TextosZona02b.texto("zona02b.gestionmodelovistasswift.046")
        case .restaurar: return TextosZona02b.texto("zona02b.gestionmodelovistasswift.047")
        default: return TextosZona02b.texto("zona02b.gestionmodelovistasswift.048")
        }
    }
}

// MARK: - Progreso y resultado

/// Trabajo en curso (barra en bytes, paso y Cancelar) o desenlace de la última operación.
struct EstadoGestionVista: View {
    let gestion: AlmacenGestion
    /// Si se da, solo se muestra cuando la operación es de ese modelo (la ficha).
    var modelo: String?

    private var propio: Bool { modelo == nil || gestion.modeloActivo == modelo }

    var body: some View {
        if propio {
            switch gestion.fase {
            case let .trabajo(estado, nombre):
                progreso(estado, nombre: nombre)
            case let .ocupada(texto):
                Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .accessibilityLabel(texto)
            case .inactiva:
                if let resultado = gestion.resultado { resultadoVista(resultado) }
            }
        }
    }

    private func progreso(_ estado: EstadoTrabajoGestion, nombre: String) -> some View {
        let total = estado.progreso?.total.map { FormatoNumeros.bytes(Int64($0)) }
        let hechos = estado.progreso?.hechos.map { FormatoNumeros.bytes(Int64($0)) }
        let cifras: String
        if let hechos, let total {
            cifras = TextosZona02b.texto("zona02b.gestionmodelovistasswift.103", [hechos, total])
        } else {
            cifras = hechos ?? total ?? ""
        }
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                InsigniaBrida(TextosZona02b.texto("zona02b.gestionmodelovistasswift.049"), tono: .trabajando)
                Text(nombre).font(Estilo.mono(12)).foregroundStyle(Estilo.texto).lineLimit(1)
                Spacer(minLength: Estilo.espacioMicro)
                Text(cifras.isEmpty ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.050") : cifras)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
            }
            BarraCapacidad(fraccion: estado.fraccion ?? 0, tinte: Estilo.acento, altura: 4)
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(gestion.cancelacionPedida ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.051") : (estado.paso ?? ""))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.043")) { Task { await gestion.cancelarTrabajo() } }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                    .disabled(!estado.cancelable || gestion.cancelacionPedida)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.gestionmodelovistasswift.096", [String(describing: (nombre)), cifras.isEmpty ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.095") : cifras]))
        .accessibilityValue(estado.fraccion.map { FormatoNumeros.porCiento("\(Int(($0 * 100).rounded()))") } ?? "")
    }

    private func resultadoVista(_ resultado: ResultadoGestionModelo) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            // Una sola frase para VoiceOver: por separado leía el botón entre el título y el detalle.
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                InsigniaBrida(resultado.correcto ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.052") : TextosZona02b.texto("zona02b.gestionmodelovistasswift.097"), tono: resultado.correcto ? .activo : .error)
                VStack(alignment: .leading, spacing: 2) {
                    Text(resultado.titulo).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                    Text(resultado.detalle).font(Estilo.ayuda)
                        .foregroundStyle(resultado.correcto ? Estilo.textoCuerpo : Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Estilo.espacioMicro)
            Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.053")) { gestion.descartarResultado() }
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                .accessibilityLabel(TextosZona02b.texto("zona02b.gestionmodelovistasswift.054", [String(describing: (resultado.titulo))]))
        }
    }
}

// MARK: - Bloque «Disco» de la ficha

struct GestionModeloVista: View {
    let fila: FilaModelo
    let gestion: AlmacenGestion
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @State private var tamano: TamanoGestion?
    @State private var errorTamano: String?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    private var modelo: ModeloSnapshot { fila.modelo }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02b.texto("zona02b.gestionmodelovistasswift.055")).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            cifras
            acciones
                .disabled(gestion.ocupado)
            EstadoGestionVista(gestion: gestion, modelo: modelo.id)
        }
        .task(id: "\(modelo.id)-\(gestion.bytes(de: modelo.id) ?? -1)") { await leerTamano() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.gestionmodelovistasswift.056", [modelo.nombreVisible]))
    }

    /// Cuatro acciones en el ancho de la ficha (1100 pt) no caben siempre enteras. Primero se intenta la fila
    /// completa; si no entra, «Respaldar…» y «Mover…» pasan a un menú de acciones de Brida. Ninguna variante
    /// recorta el rótulo de «Verificar» ni de «Eliminar…».
    @ViewBuilder
    private var acciones: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Estilo.espacioControl) {
                botonVerificar
                botonRespaldar
                botonMover
                botonFinder
                Spacer(minLength: 0)
                botonEliminar
            }
            HStack(spacing: Estilo.espacioControl) {
                botonVerificar
                menuMas
                Spacer(minLength: 0)
                botonEliminar
            }
            // Último recurso: dos filas. Siempre cabe, y ningún rótulo se comprime.
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioControl) {
                    botonVerificar
                    menuMas
                    Spacer(minLength: 0)
                }
                HStack(spacing: Estilo.espacioControl) {
                    Spacer(minLength: 0)
                    botonEliminar
                }
            }
        }
    }

    private var menuMas: some View {
        MenuAccionesBrida(TextosZona02b.texto("zona02b.gestionmodelovistasswift.057"), acciones: [
            AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.gestionmodelovistasswift.058")) { respaldar() },
            AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.gestionmodelovistasswift.059")) { mover() },
            AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.gestionmodelovistasswift.060"), habilitada: tienePesosLocales) { mostrarEnFinder() },
        ])
        .accessibilityLabel(TextosZona02b.texto("zona02b.gestionmodelovistasswift.061", [modelo.nombreVisible]))
    }

    private var botonVerificar: some View {
        Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.062")) { Task { await gestion.verificar(id: modelo.id, nombre: modelo.nombreVisible) } }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
    }

    private var botonRespaldar: some View {
        Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.058")) { respaldar() }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
    }

    private var botonMover: some View {
        Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.059")) { mover() }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
    }

    /// Sin medida todavía se deja pulsar (el aviso de «sin pesos» llega del servicio); con medida y sin pesos, no.
    private var tienePesosLocales: Bool {
        tamano.map { ($0.desglose["pesos"] ?? 0) > 0 || ($0.externo == true && $0.sinMedir == nil) } ?? true
    }

    private var botonFinder: some View {
        Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.060")) { mostrarEnFinder() }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .disabled(!tienePesosLocales)
            .tooltipBrida(tienePesosLocales ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.063")
                                            : TextosZona02b.texto("zona02b.gestionmodelovistasswift.064"))
    }

    private var botonEliminar: some View {
        Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.065")) { Task { await GestionAcciones.eliminar(fila, gestion) } }
            .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
            .fixedSize()
    }

    private func mostrarEnFinder() { Task { await GestionAcciones.mostrarEnFinder(fila, gestion) } }
    private func respaldar() { Task { await GestionAcciones.respaldar(fila, gestion) } }
    private func mover() { Task { await GestionAcciones.mover(fila, gestion) } }

    @ViewBuilder
    private var cifras: some View {
        if let tamano, let motivo = tamano.sinMedir {
            FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.066"), TextosZona02b.texto("zona02b.gestionmodelovistasswift.072"), anchoClave: 104,
                           ausente: DatoAusente(causa: Self.causa(motivo),
                                                accion: (TextosZona02b.texto("zona02b.gestionmodelovistasswift.087"), { Task { await leerTamano() } })))
            filaCarpeta(tamano)
        } else if let tamano, tamano.externo == true {
            FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.066"), FormatoNumeros.bytes(tamano.bytesTotal), anchoClave: 104,
                           ausente: Self.falta(sinMedir: nil, piezas: tamano.faltan).map { DatoAusente(causa: $0) })
            filaCarpeta(tamano)
            Text(TextosZona02b.texto("zona02b.gestion.fueradebiblioteca"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        } else if let tamano {
            FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.066"), FormatoNumeros.bytes(tamano.bytesTotal), anchoClave: 104,
                           ausente: Self.falta(sinMedir: nil, piezas: tamano.faltan).map { DatoAusente(causa: $0) })
            filaCarpeta(tamano)
            FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.067"), tamano.bytesLiberables == tamano.bytesTotal
                ? FormatoNumeros.bytes(tamano.bytesLiberables)
                : TextosZona02b.texto("zona02b.gestionmodelovistasswift.098", [String(describing: (FormatoNumeros.bytes(tamano.bytesLiberables)))]),
                           anchoClave: 104)
            FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.070"), desglose(tamano), anchoClave: 104)
            FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.071"), FormatoNumeros.archivos(tamano.archivosN), anchoClave: 104)
        } else if let errorTamano {
            FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.066"), TextosZona02b.texto("zona02b.gestionmodelovistasswift.072"), anchoClave: 104,
                           ausente: DatoAusente(causa: errorTamano))
        } else {
            FilaClaveValor(TextosZona02b.texto("zona02b.gestionmodelovistasswift.066"), TextosZona02b.texto("zona02b.gestionmodelovistasswift.073"), anchoClave: 104)
        }
    }

    @ViewBuilder
    private func filaCarpeta(_ t: TamanoGestion) -> some View {
        if let ruta = t.ruta {
            FilaClaveValor(TextosZona02b.texto("zona02b.gestion.carpeta"), ruta.abreviandoCarpetaPersonal, anchoClave: 104)
        }
    }

    /// Por qué no se sabe el tamaño y qué hacer; un modelo sin medir nunca se enseña como «0 B».
    static func causa(_ motivo: MotivoSinMedir) -> String {
        switch motivo {
        case .ausente: TextosZona02b.texto("zona02b.gestion.sinmedirausente")
        case .sinRespuesta: TextosZona02b.texto("zona02b.gestion.sinmedirsinrespuesta")
        case .sinRuta, .estructural: TextosZona02b.texto("zona02b.gestion.sinmedirsinruta")
        }
    }

    /// Qué le falta a un modelo en el disco: sus pesos o una de las piezas que los acompañan.
    static func falta(sinMedir: MotivoSinMedir?, piezas: [PiezaAuxiliar]?) -> String? {
        if let sinMedir { return causa(sinMedir) }
        let causas = (piezas ?? []).map { pieza in
            switch pieza {
            case .vision: TextosZona02b.texto("zona02b.gestion.faltavision")
            case .borrador: TextosZona02b.texto("zona02b.gestion.faltaborrador")
            case .otra: TextosZona02b.texto("zona02b.gestion.faltapieza")
            }
        }
        return causas.isEmpty ? nil : causas.joined(separator: " ")
    }

    private func desglose(_ t: TamanoGestion) -> String {
        let nombres = [("pesos", TextosZona02b.texto("zona02b.gestionmodelovistasswift.100")),
                       ("tokenizer", TextosZona02b.texto("zona02b.gestionmodelovistasswift.101")),
                       ("configuracion", TextosZona02b.texto("zona02b.gestionmodelovistasswift.074")),
                       ("otros", TextosZona02b.texto("zona02b.gestionmodelovistasswift.102"))]
        let partes = nombres.compactMap { clave, titulo in
            t.desglose[clave].flatMap { $0 > 0 ? "\(titulo) \(FormatoNumeros.bytes($0))" : nil }
        }
        return partes.isEmpty ? TextosZona02b.texto("zona02b.gestionmodelovistasswift.075", [String(describing: (almacenamiento.en))]) : partes.joined(separator: " · ")
    }

    private func leerTamano() async {
        do {
            let sobre = try await gestion.clienteLectura.gestionTamano(modelo.id)
            if let datos = sobre.datos, sobre.correcto {
                tamano = datos
                errorTamano = nil
            } else {
                tamano = nil
                errorTamano = sobre.fallo?.mensaje ?? TextosZona02b.texto("zona02b.gestionmodelovistasswift.076")
            }
        } catch {
            tamano = nil
            errorTamano = ErrorLegible.causaEnFrase(error)
        }
    }
}

// MARK: - Acciones compartidas (ficha, menú contextual y chip)

@MainActor
enum GestionAcciones {
    static func eliminar(_ fila: FilaModelo, _ gestion: AlmacenGestion) async {
        await gestion.preparar(.eliminar, id: fila.modelo.id, nombre: fila.modelo.nombreVisible, modo: .papelera)
    }

    static func mostrarEnFinder(_ fila: FilaModelo, _ gestion: AlmacenGestion) async {
        await gestion.mostrarEnFinder(id: fila.modelo.id, nombre: fila.modelo.nombreVisible)
    }

    static func respaldar(_ fila: FilaModelo, _ gestion: AlmacenGestion) async {
        guard let carpeta = elegirCarpeta(
            prompt: TextosZona02b.texto("zona02b.gestionmodelovistasswift.077"),
            mensaje: TextosZona02b.texto("zona02b.gestionmodelovistasswift.099", [fila.modelo.nombreVisible])) else { return }
        await gestion.preparar(.respaldar, id: fila.modelo.id, nombre: fila.modelo.nombreVisible, destino: carpeta.path)
    }

    static func mover(_ fila: FilaModelo, _ gestion: AlmacenGestion) async {
        guard let carpeta = elegirCarpeta(
            prompt: TextosZona02b.texto("zona02b.gestionmodelovistasswift.080"),
            mensaje: TextosZona02b.texto("zona02b.gestionmodelovistasswift.081", [String(describing: (NombreAlmacenamiento.actual.de)), fila.modelo.nombreVisible]),
            inicio: gestion.raizModelos) else { return }
        await gestion.preparar(.mover, id: fila.modelo.id, nombre: fila.modelo.nombreVisible, destino: carpeta.path)
    }

    static func restaurar(_ gestion: AlmacenGestion) async {
        guard let paquete = elegirCarpeta(
            prompt: TextosZona02b.texto("zona02b.gestionmodelovistasswift.082"),
            mensaje: TextosZona02b.texto("zona02b.gestionmodelovistasswift.083", [String(describing: (NombreAlmacenamiento.actual.en))])) else { return }
        await gestion.preparar(.restaurar, id: nil, nombre: paquete.deletingPathExtension().lastPathComponent,
                               paquete: paquete.path)
    }

    static func elegirCarpeta(prompt: String, mensaje: String, inicio: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = mensaje
        if let inicio { panel.directoryURL = URL(fileURLWithPath: inicio) }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

// MARK: - Chip del Inventario

/// Total del inventario (sin contar dos veces lo compartido), libre del volumen y restaurar.
struct ChipInventario: View {
    let gestion: AlmacenGestion
    /// Las filas listadas con su tamaño en disco: el pie suma esta misma
    /// fuente.
    let filas: [FilaTamanoInventario]

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            contenido
            Spacer(minLength: Estilo.espacioMicro)
            Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.084")) { Task { await GestionAcciones.restaurar(gestion) } }
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                .fixedSize()
                .disabled(gestion.ocupado)
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var contenido: some View {
        switch gestion.inventario {
        case .cargando:
            Text(TextosZona02b.texto("zona02b.gestionmodelovistasswift.085"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        case let .error(motivo):
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02b.texto("zona02b.gestionmodelovistasswift.086", [String(describing: (motivo))]))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.estadoError).lineLimit(2)
                Button(TextosZona02b.texto("zona02b.gestionmodelovistasswift.087")) { Task { await gestion.cargarInventario() } }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
            }
        case let .listo(inv):
            listo(inv)
        }
    }

    private func listo(_ inv: InventarioGestion) -> some View {
        let usado = inv.volumen.total.flatMap { total in inv.volumen.libre.map { total - $0 } }
        let fraccion = inv.volumen.total.flatMap { total in usado.map { Double($0) / Double(max(total, 1)) } }
        // Decisión 5: el total del pie sale de la misma fuente que las filas
        // listadas: así el pie no puede decir «0 B» mientras lista modelos. Los de
        // tamaño desconocido no suman y el pie lo indica con cota y aviso.
        let total = PieInventarioTotal.calcular(filas, inventario: inv)
        var cifras = [CifraBarra(etiqueta: TextosZona02b.texto("zona02b.gestionmodelovistasswift.088"), valor: PieInventarioTotal.texto(total),
                                 ayuda: PieInventarioTotal.nota(total)
                                     ?? inv.nota ?? TextosZona02b.texto("zona02b.gestionmodelovistasswift.089")),
                      CifraBarra(etiqueta: TextosZona02b.texto("zona02b.gestionmodelovistasswift.090"), valor: inv.volumen.libre.map(FormatoNumeros.bytes) ?? TextosZona02b.texto("zona02b.gestionmodelovistasswift.072"))]
        if let volumen = inv.volumen.total {
            cifras.append(CifraBarra(etiqueta: TextosZona02b.texto("zona02b.gestionmodelovistasswift.091"), valor: FormatoNumeros.bytes(volumen)))
        }
        return HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            BarraCifrasBrida(cifras: cifras, fraccion: fraccion)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02b.texto("zona02b.gestionmodelovistasswift.092", [String(describing: (PieInventarioTotal.texto(total)))])
                    + (inv.volumen.libre.map(FormatoNumeros.bytes) ?? TextosZona02b.texto("zona02b.gestionmodelovistasswift.093")))
        }
    }
}

// MARK: - Inyección compartida (Inventario y ventana de ficha)

private struct ModificadorGestionModelos: ViewModifier {
    let gestion: AlmacenGestion?

    func body(content: Content) -> some View {
        content
            .environment(gestion)
            .hojaBrida(item: Binding(
                get: { gestion?.solicitud },
                set: { if $0 == nil { gestion?.solicitud = nil } }
            ), titulo: gestion?.solicitud.map { AlmacenGestion.titulo($0.operacion, nombre: $0.nombre) }
                ?? TextosZona02b.texto("zona02b.gestionmodelovistasswift.094")) { solicitud in
                if let gestion { HojaGestionModelo(solicitud: solicitud, gestion: gestion) }
            }
    }
}

extension View {
    /// Pone el almacén de gestión en el entorno y presenta su hoja de confirmación.
    func gestionModelos(_ gestion: AlmacenGestion?) -> some View {
        modifier(ModificadorGestionModelos(gestion: gestion))
    }
}

extension AlmacenGestion {
    /// Un único almacén por instancia de app: las ventanas serializan operaciones y
    /// comparten la misma hoja, el estado y el progreso.
    static func para(_ app: AlmacenApp) -> AlmacenGestion {
        if let existente = app.almacenGestion { return existente }
        let nuevo = AlmacenGestion(cliente: app.cliente, alCambiarCatalogo: { [weak app] in
            // Invalidar la instantánea antes de releer el catálogo.
            await app?.cambiarCatalogoDeModelos()
        })
        app.almacenGestion = nuevo
        return nuevo
    }
}
