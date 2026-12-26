//
//  VistaAsistentePrimeraEjecucion.swift — dónde se guardan los modelos
//
//  Una pregunta y sus respuestas: cada disco que vale, con lo que le queda libre. Se abre desde Inicio y desde Ajustes.
//  Nada se escribe hasta «Guardar aquí»; cerrarla no deja nada a medias. Lo que Brida ha visto del Mac y las carpetas
//  que cambian van en «Más detalles».
//

import GestorModelosCore
import SwiftUI

struct VistaAsistentePrimeraEjecucion: View {
    @Environment(\.cerrarBrida) private var cerrar
    @State private var almacen: AlmacenPrimeraEjecucion

    init(almacen: AlmacenPrimeraEjecucion = AlmacenPrimeraEjecucion()) {
        _almacen = State(initialValue: almacen)
    }

    private var ocupado: Bool { almacen.fase == .revisando || almacen.fase == .guardando }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02b.texto("zona02b.biblioteca.pregunta"))
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(TextosZona02b.texto("zona02b.biblioteca.ayuda"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            }
            .fixedSize(horizontal: false, vertical: true)
            DesplazableBrida {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    sitios
                    avisos
                    if almacen.detectado != nil { DivulgacionProgresivaBrida { detalles } }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
            pie
        }
        .padding(Estilo.espacioSeccion)
        .frame(minWidth: 560, idealWidth: 640)
        .task { await almacen.revisar() }
    }

    // MARK: Dónde

    @ViewBuilder
    private var sitios: some View {
        if case .error(let mensaje) = almacen.fase, almacen.detectado?.raices == nil {
            EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.biblioteca.sin-mirar"), causa: mensaje, esError: true) {
                Task { await almacen.revisar() }
            }
        } else if almacen.detectado?.raices == nil {
            EstadoCargando(seccion: TextosZona02b.texto("zona02b.biblioteca.tus-discos"), forma: .lineas)
        } else if candidatos.isEmpty {
            Text(TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.013"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(spacing: Estilo.espacioControl) {
                ForEach(candidatos, id: \.self) { ruta in
                    SitioBiblioteca(nombre: Self.nombre(ruta), carpeta: ruta.abreviandoCarpetaPersonal, libreGib: libre(ruta),
                                    actual: ruta == guardada, elegido: ruta == almacen.plan?.rutas["nvme"]) {
                        Task { await almacen.elegirBiblioteca(ruta) }
                    }
                }
            }
            .disabled(ocupado)
        }
    }

    private var candidatos: [String] {
        guard let raices = almacen.detectado?.raices else { return [] }
        return BibliotecaPrimeraEjecucion.candidatas(
            volumenes: raices.volumenes, actual: raices.actuales.first { $0.clave == "nvme" },
            carpetaPersonal: FileManager.default.homeDirectoryForCurrentUser,
            protegerDiscoInterno: almacen.protegerDiscoInterno)
    }

    /// La que ya está guardada, si la hay.
    private var guardada: String? {
        guard let raices = almacen.detectado?.raices, raices.origen == "configuracion" else { return nil }
        return raices.actuales.first { $0.clave == "nvme" }?.ruta
    }

    /// «Este Mac» o el nombre del disco, como en el Finder.
    static func nombre(_ ruta: String) -> String {
        guard !RaizModelos.esDeEsteMac(ruta) else { return TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.005") }
        return ruta.split(separator: "/").dropFirst().first.map(String.init) ?? ruta
    }

    private func libre(_ ruta: String) -> Double? {
        let raices = (almacen.detectado?.raices?.actuales ?? []) + (almacen.detectado?.raices?.propuesta ?? [])
        return raices.first { $0.clave == "nvme" && $0.ruta == ruta }?.libreGib
    }

    // MARK: Avisos

    /// Un solo aviso sobre la carpeta guardada y, debajo, lo que impide guardar.
    @ViewBuilder
    private var avisos: some View {
        if almacen.detectado?.raices?.error != nil {
            aviso(TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.001"))
        } else if let volumen = almacen.volumenesNoMontadosDelPlan.sorted().first {
            aviso(TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.002", [volumen]))
        } else if let volumen = almacen.volumenesGuardadosNoMontados.sorted().first {
            aviso(TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.003", [volumen]))
        } else {
            ForEach(almacen.problemas, id: \.self) { aviso($0) }
        }
        if let libre = almacen.detectado?.disco?.libreGib, libre < Double(almacen.detectado?.raices?.avisoEspacioGib ?? 20) {
            aviso(TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.022"), tono: Estilo.estadoTrabajando)
        }
        if case .error(let mensaje) = almacen.fase, almacen.detectado?.raices != nil { aviso(mensaje) }
    }

    private func aviso(_ texto: String, tono: Color = Estilo.estadoError) -> some View {
        Text(texto).font(Estilo.descripcion).foregroundStyle(tono).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Más detalles

    private var detalles: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let mac = almacen.detectado?.mac {
                dato(TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.005"),
                     [mac.chip ?? mac.modelo, mac.ramGib.map { FormatoNumeros.gib($0) }, mac.macos.map { "macOS \($0)" }]
                        .compactMap(\.self).joined(separator: " · "))
            }
            if let modelos = almacen.detectado?.modelos {
                dato(TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.018"), FormatoNumeros.entero(modelos.repositorios))
            }
            let instalados = (almacen.detectado?.motores ?? []).filter(\.instalado).map(\.nombre)
            if !instalados.isEmpty {
                dato(TextosZona02b.texto("zona02b.primeraejecuciondeteccionprimera.028"), instalados.joined(separator: ", "))
            }
            ForEach(almacen.cambios) { cambio in
                dato(PlanRaicesPrimeraEjecucion.tituloVisible(cambio.clave), cambio.nueva.abreviandoCarpetaPersonal)
                    .tooltipBrida("\(cambio.anterior) → \(cambio.nueva)")
            }
        }
    }

    private func dato(_ titulo: String, _ valor: String) -> some View {
        FilaClaveValor(titulo, valor, anchoClave: 150)
    }

    // MARK: Pie

    private var pie: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            if let hecho {
                Text(hecho).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(TextosZona02b.texto("zona02b.primeraejecucionvistaasistentepr.002")) { cerrar() }
                .buttonStyle(.bridaSecundario)
            if guardado == nil, almacen.plan != nil {
                Button(TextosZona02b.texto("zona02b.biblioteca.guardar")) { Task { await almacen.guardar() } }
                    .buttonStyle(.bridaPrimario)
                    .disabled(!almacen.puedeGuardar)
            }
        }
    }

    private var guardado: String? {
        if case .guardado = almacen.fase { TextosZona02b.texto("zona02b.primeraejecucionvistaasistentepr.007") } else { nil }
    }

    private var hecho: String? {
        switch almacen.fase {
        case .revisando where almacen.detectado != nil: TextosZona02b.texto("zona02b.primeraejecucionvistaasistentepr.005")
        case .guardando: TextosZona02b.texto("zona02b.primeraejecucionvistaasistentepr.006")
        default: guardado
        }
    }
}

/// Un disco donde pueden vivir los modelos.
private struct SitioBiblioteca: View {
    let nombre: String
    let carpeta: String
    let libreGib: Double?
    /// Es donde se guardan ahora.
    let actual: Bool
    let elegido: Bool
    let elegir: () -> Void

    var body: some View {
        Button(action: elegir) {
            HStack(spacing: Estilo.espacioGrupo) {
                IconoPixel(.almacenamiento, tamano: .grande)
                    .foregroundStyle(elegido ? Estilo.acento : Estilo.textoSecundario).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1).tooltipBrida(nombre)
                        if actual { ConteoBrida(TextosZona02b.texto("zona02b.biblioteca.actual")) }
                    }
                    Text([libreGib.map { TextosZona02b.texto("zona02b.biblioteca.libres", [FormatoNumeros.bytes(gib: $0)]) }, carpeta]
                        .compactMap(\.self).joined(separator: " · "))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).lineLimit(1).truncationMode(.middle).tooltipBrida(carpeta)
                }
                Spacer(minLength: 0)
                IconoPixel(.aplicado).foregroundStyle(Estilo.acento).opacity(elegido ? 1 : 0).accessibilityHidden(true)
            }
            .padding(Estilo.espacioGrupo)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                Estilo.forma(.control).strokeBorder(elegido ? Estilo.acento : Estilo.bordeControl, lineWidth: elegido ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(elegido ? .isSelected : [])
    }
}
