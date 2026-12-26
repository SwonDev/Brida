//
//  Pruebas de estados vacíos y cabeceras de la Galería y el Explorador.
//
//  Comportamiento de las reglas puras que estrenan estos arreglos: la lectura
//  real de la cabecera de Galería (con hora, nunca inventada), la pestaña de la
//  Galería que abre el Estudio en su modalidad y el ancho de la ayuda de
//  cabecera que ya no trunca a 1440 pt.
//

import AppKit
import Foundation
import Observation
import SwiftUI
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Estados vacíos y cabeceras", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct EstadosGaleriaExploradorTests {
    // MARK: - Galería: hora de la última lectura completada

    private static let horaLectura = Date(timeIntervalSince1970: 1_765_000_000)

    @Test("La instantánea cita su hora; sin hora guardada, no la inventa")
    func lecturaInstantanea() {
        let conHora = VistaGaleria.lecturaCabecera(
            total: "12 generaciones", desdeInstantanea: true,
            horaInstantanea: Self.horaLectura, horaLecturaViva: nil)
        #expect(conHora.hasPrefix("Datos de la última sesión ("))
        #expect(conHora.hasSuffix(")"))

        let sinHora = VistaGaleria.lecturaCabecera(
            total: "12 generaciones", desdeInstantanea: true,
            horaInstantanea: nil, horaLecturaViva: nil)
        #expect(sinHora == "Datos de la última sesión")
    }

    @Test("Sin lectura viva todavía lo dice; nunca un «Actualizado» vacío")
    func lecturaSinDatos() {
        let texto = VistaGaleria.lecturaCabecera(
            total: "", desdeInstantanea: false,
            horaInstantanea: nil, horaLecturaViva: nil)
        #expect(texto == "Aún sin mirar")
    }

    @Test("Con lectura viva cita la hora de la lectura y el recuento, una sola vez")
    func lecturaViva() {
        let horaEsperada = FormatoNumeros.hora(Self.horaLectura)
        let texto = VistaGaleria.lecturaCabecera(
            total: "12 generaciones", desdeInstantanea: false, horaInstantanea: nil,
            horaLecturaViva: Self.horaLectura)
        #expect(texto == "Actualizado: \(horaEsperada) · 12 generaciones")
        #expect(texto.components(separatedBy: "Actualizado").count == 2)
    }

    @Test("El tiempo relativo vive solo en la ayuda emergente, no en la cabecera")
    func lecturaTooltipRelativa() {
        let tooltip = VistaGaleria.lecturaTooltip(
            desdeInstantanea: false, horaLecturaViva: Self.horaLectura.addingTimeInterval(-120),
            ahora: Self.horaLectura)
        #expect(tooltip == "Actualizado hace 2 min")
        // La instantánea y la ausencia de lectura no tienen tooltip relativo.
        let instantanea = VistaGaleria.lecturaTooltip(
            desdeInstantanea: true, horaLecturaViva: Self.horaLectura, ahora: Self.horaLectura)
        #expect(instantanea == nil)
        let sinLectura = VistaGaleria.lecturaTooltip(
            desdeInstantanea: false, horaLecturaViva: nil, ahora: Self.horaLectura)
        #expect(sinLectura == nil)
    }

    @Test("El almacén conserva la hora y la vista que aparece más tarde presenta")
    func horaPersistidaAlVolverALaVista() async {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("galeria-hora-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let instantanea = AlmacenInstantaneaSeccion<InstantaneaGaleria>(
            url: carpeta.appendingPathComponent("galeria-v1.json"))
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            orden == .generacionesListar ? respuestaFixture(orden, "generaciones_listar_vacio") : nil
        })
        let almacen = AlmacenGaleria(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                     instantanea: instantanea, avisos: NotificationCenter(),
                                     reloj: { Self.horaLectura })
        await almacen.recargar(argumentos: [])
        #expect(almacen.horaLecturaCompletada == Self.horaLectura)

        let registro = RegistroHoraGaleria()
        let contenido = VistaSelloHoraGaleria(hora: almacen.horaLecturaCompletada, registro: registro)
        let anfitriona = NSHostingView(rootView: contenido)
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 360, height: 100),
                               styleMask: [], backing: .buffered, defer: false)
        ventana.contentView = anfitriona
        anfitriona.frame = ventana.contentView?.bounds ?? .zero
        ventana.displayIfNeeded()
        defer { ventana.orderOut(nil) }

        let registrada = await esperarConPlazo(cada: .milliseconds(5), plazo: .seconds(10)) {
            ventana.displayIfNeeded()
            return registro.hora != nil
        }
        #expect(registrada, "la vista debe registrar la hora al aparecer")
        #expect(Date() > Self.horaLectura)
        #expect(registro.hora == Self.horaLectura)
        let horaEsperada = FormatoNumeros.hora(Self.horaLectura)
        #expect(VistaGaleria.lecturaCabecera(total: "0 generaciones", desdeInstantanea: false,
                                             horaInstantanea: nil, horaLecturaViva: registro.hora)
                == "Actualizado: \(horaEsperada) · 0 generaciones")
    }

    @Test("La semilla de captura no sella una hora que la cabecera presente como lectura real")
    func semillaSinHoraReal() async {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("galeria-semilla-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let instantanea = AlmacenInstantaneaSeccion<InstantaneaGaleria>(
            url: carpeta.appendingPathComponent("galeria-v1.json"))
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            orden == .generacionesListar ? respuestaFixture(orden, "generaciones_listar_vacio") : nil
        })
        let almacen = AlmacenGaleria(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                     instantanea: instantanea, avisos: NotificationCenter(),
                                     reloj: { Self.horaLectura })
        await almacen.recargar(argumentos: ["--seccion=galeria", "--volumen=generaciones",
                                            "--volumen-n=3"])
        #expect(almacen.fase == .listo, "la semilla carga sus filas")
        #expect(almacen.total == 3, "la semilla pide tres filas")
        #expect(almacen.horaLecturaCompletada == nil, "la semilla no es una lectura real")
        #expect(VistaGaleria.lecturaCabecera(total: "\(almacen.total) generaciones",
                                             desdeInstantanea: false, horaInstantanea: nil,
                                             horaLecturaViva: almacen.horaLecturaCompletada)
                == "Aún sin mirar")
    }

    @Test("El aviso de instantánea no repite la hora de la cabecera")
    func avisoNoDuplicaHora() {
        let texto = AvisoInstantanea.textoAviso(motivo: "Error de red", hora: Self.horaLectura,
                                                    mostrarHoraEnAviso: false)
        #expect(texto == "Datos de la última sesión; no se pudo actualizar: Error de red")
        #expect(!texto.contains(FormatoNumeros.hora(Self.horaLectura)))
    }

    @Test("El refresco recupera el aviso corto sin una hora duplicada")
    func avisoActualizando() {
        let aviso = IndicadorCabecera(desdeInstantanea: true, refrescando: true, hora: Self.horaLectura)
        #expect(aviso.texto == "Actualizando…")
    }

    @Test("La cabecera de Galería conecta el refresco con el aviso")
    func indicadorActualizandoEnCabecera() {
        #expect(VistaGaleria.indicadorActualizandoCabecera(refrescando: true)?.texto == "Actualizando…")
        #expect(VistaGaleria.indicadorActualizandoCabecera(refrescando: false) == nil)
    }

    @Test("El menú dice qué cambia cada densidad")
    func titulosDensidadEnMenu() {
        #expect(DensidadVistaBrida.allCases.map(\.tituloMenu) == ["Más espacio entre modelos", "Menos espacio entre modelos"])
    }

    // MARK: - Galería: abrir el Estudio en la modalidad de la pestaña

    @Test("Cada pestaña abre el Estudio en su modalidad; la Papelera, en la de defecto")
    func modalidadDelEstudio() {
        #expect(VistaGaleria.modalidadEstudio(de: .imagen) == .imagen)
        #expect(VistaGaleria.modalidadEstudio(de: .video) == .video)
        #expect(VistaGaleria.modalidadEstudio(de: .voz) == .voz)
        #expect(VistaGaleria.modalidadEstudio(de: .musica) == .musica)
        #expect(VistaGaleria.modalidadEstudio(de: .audio) == .audio)
        #expect(VistaGaleria.modalidadEstudio(de: .tresD) == .tresD)
        #expect(VistaGaleria.modalidadEstudio(de: .papelera) == nil)
    }

    // MARK: - Cabecera: la ayuda ya no trunca a 1440 pt

    @Test("El ancho de la ayuda deja envolver el subtítulo largo a dos líneas sin recortarlo")
    func anchoDeAyuda() {
        // Una frase larga de ayuda debe caber en dos líneas a 720 pt; el ancho
        // anterior (560) la cortaba a media palabra. Se mide con la fuente de la
        // ayuda (Inter 12 pt, la que usa `AyudaUnaLineaBrida`).
        let frase = "OpenTUI Mono: OpenMono 1.000 de Anomaly, convertido a TrueType para que la interfaz muestre el texto sin depender de la fuente del sistema."
        let fuente = NSFont(name: Estilo.Familia.lectura.rawValue, size: 12) ?? NSFont.systemFont(ofSize: 12)
        let anfitriona = NSHostingView(rootView: AyudaUnaLineaBrida(frase)
            .frame(width: ContratoUX.anchoAyuda, alignment: .leading))
        anfitriona.frame = NSRect(x: 0, y: 0, width: ContratoUX.anchoAyuda, height: 120)
        anfitriona.layoutSubtreeIfNeeded()
        let altoDeLinea = fuente.boundingRectForFont.height
        let altoReal = anfitriona.fittingSize.height
        #expect(altoReal > altoDeLinea * 1.4, "el subtítulo debe envolver a una segunda línea")
        #expect(altoReal <= altoDeLinea * 2.5, "la ayuda no debe superar las dos líneas")
    }

    @Test("La cabecera del Explorador conserva la ayuda tras quitar el argumento duplicado")
    func ayudaExploradorSinDuplicado() throws {
        let frase = "Busca repositorios de Hugging Face y consulta su ficha."
        // Lo que produce la llamada corregida: solo `subtitulo`, sin repetir `ayuda`.
        // La línea de ayuda se guarda siempre, con frase o sin ella, para que lo de
        // debajo no cambie de sitio al llegar; en línea con el título no hace falta.
        let conDatos = try MedidorBrida.medir(
            CabeceraSeccion(titulo: "Explorador HF", datos: DatosCabecera(subtitulo: frase)),
            ancho: 900)
        let sinDatos = try MedidorBrida.medir(
            CabeceraSeccion(titulo: "Explorador HF", datos: DatosCabecera(subtitulo: nil)),
            ancho: 900)
        let enLinea = try MedidorBrida.medir(
            CabeceraSeccion(titulo: "Explorador HF", datos: DatosCabecera(subtitulo: frase, enLinea: true)),
            ancho: 900)
        #expect(conDatos.height == sinDatos.height, "al llegar la ayuda, lo de debajo no se mueve")
        #expect(conDatos.height > enLinea.height,
                "la ayuda vía subtítulo debe seguir sumando su línea a la cabecera")
        let arbol = EscenaArbol(CabeceraSeccion(titulo: "Explorador HF", datos: DatosCabecera(subtitulo: frase)), ancho: 900, alto: 200)
        defer { arbol.cerrar() }
        #expect(arbol.textos.contains(frase), "\(arbol.textos)")
    }
}

@MainActor
@Observable
private final class RegistroHoraGaleria {
    var hora: Date?
}

private struct VistaSelloHoraGaleria: View {
    let hora: Date?
    let registro: RegistroHoraGaleria

    var body: some View {
        Text("Prueba de hora")
            .modifier(SelloHoraLecturaGaleria(hora: hora) { registro.hora = $0 })
    }
}
