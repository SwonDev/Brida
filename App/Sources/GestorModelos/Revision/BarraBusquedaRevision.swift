//
//  BarraBusquedaRevision.swift — buscar dentro del código: estado, barra y lista de coincidencias
//
//  La barra vive entre la cabecera del archivo y la tabla. El estado guarda la consulta, los resultados que llegan de
//  «MotorBusquedaRevision» y cuál de las coincidencias se está mirando.
//

import Foundation
import GestorModelosCore
import Observation
import SwiftUI

@Observable
@MainActor
final class EstadoBusquedaRevision {
    /// Si la barra está a la vista.
    private(set) var visible = false
    var consulta = ConsultaBusqueda()
    /// Se pide el foco para el campo (al abrir la barra con ⌘F).
    var focoPedido = false

    private(set) var resultado = ResultadoBusquedaRevision()
    private(set) var buscando = false
    /// Lleva un rato: hasta entonces se deja a la vista lo de antes, para que no parpadee con cada letra.
    private(set) var tarda = false
    private(set) var error: ErrorBusquedaRevision?
    /// Archivos que no se han leído enteros: ahí falta buscar.
    private(set) var sinLeer = 0
    /// Cambia con los resultados y con la coincidencia elegida: la tabla se repinta.
    private(set) var version = 0
    private(set) var seleccion: Int?
    /// La elegida está en otro archivo y todavía no se ha ido a ella.
    private var porVisitar = false
    /// Lo que se preguntó, y en qué archivo, para obtener `resultado`.
    @ObservationIgnored private var contestada: (consulta: ConsultaBusqueda, ruta: String?)?

    var actual: CoincidenciaRevision? { seleccion.map { resultado.coincidencias[$0] } }
    var puedeMoverse: Bool { resultado.total > 0 && !buscando }

    func abrir() {
        visible = true
        focoPedido = true
        version += 1
    }

    /// Cierra la barra sin olvidar lo escrito: al volver a abrirla se busca lo mismo.
    func cerrar() {
        (visible, focoPedido, buscando, tarda) = (false, false, false, false)
        version += 1
    }

    func empezar() { buscando = true }
    func avisarDeQueTarda() { tarda = buscando }

    /// No hay nada que buscar, o no se puede.
    func vaciar(_ error: ErrorBusquedaRevision? = nil) {
        (resultado, seleccion, sinLeer, contestada) = (ResultadoBusquedaRevision(), nil, 0, nil)
        (buscando, tarda, porVisitar, self.error) = (false, false, false, error)
        version += 1
    }

    /// Guarda lo encontrado. Devuelve a cuál hay que ir, y solo si se ha preguntado otra cosa: si lo que cambia son las
    /// líneas, quien está leyendo se queda donde está.
    func recibir(_ nuevo: ResultadoBusquedaRevision, de consulta: ConsultaBusqueda, sinLeer: Int, ruta: String?) -> CoincidenciaRevision? {
        let esOtra = contestada?.consulta != consulta
        let sigue = !esOtra && (consulta.ambito == .todos || contestada?.ruta == ruta) ? actual.flatMap(nuevo.posicion) : nil
        contestada = (consulta, ruta)
        (resultado, self.sinLeer, buscando, tarda, error) = (nuevo, sinLeer, false, false, nil)
        version += 1
        if let sigue {
            seleccion = sigue
            return nil
        }
        seleccion = nuevo.coincidencias.isEmpty ? nil : nuevo.primera
        porVisitar = !(esOtra && actual?.ruta == ruta)
        return porVisitar ? nil : actual
    }

    /// Pasa a la siguiente (1) o a la anterior (-1), dando la vuelta en los extremos.
    func mover(_ paso: Int) -> CoincidenciaRevision? {
        guard puedeMoverse, let seleccion else { return nil }
        let cuantas = resultado.coincidencias.count
        // A la que se ha elegido sin enseñarla se va primero.
        elegir(porVisitar && paso > 0 ? seleccion : (seleccion + paso + cuantas) % cuantas)
        return actual
    }

    func elegir(_ n: Int) {
        (seleccion, porVisitar) = (n, false)
        version += 1
    }
}

struct BarraBusquedaRevision: View {
    @Bindable var busqueda: EstadoBusquedaRevision
    let leyendo: Bool
    /// Por qué no se ha podido leer lo que faltaba.
    let fallo: String?
    let alMover: (Int) -> Void
    let alElegir: (Int) -> Void
    let alLeer: () -> Void
    let alCerrar: () -> Void

    @State private var enfocado = false
    @State private var mostrandoDonde = false
    @State private var puente = PuenteCampoNativoBrida()

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                campo
                InterruptorBrida(TextosRevision.t("buscar.mayusculas"), activo: $busqueda.consulta.distinguirMayusculas)
                    .tooltipBrida(TextosRevision.t("buscar.mayusculas-ayuda"))
                    .accessibilityLabel(TextosRevision.t("buscar.mayusculas"))
                InterruptorBrida(".*", activo: $busqueda.consulta.expresionRegular)
                    .tooltipBrida(TextosRevision.t("buscar.regex-ayuda"))
                    .accessibilityLabel(TextosRevision.t("buscar.regex"))
                SelectorBrida(opciones: [(AmbitoBusqueda.archivo, TextosRevision.t("buscar.este-archivo")),
                                         (AmbitoBusqueda.todos, TextosRevision.t("buscar.todos"))],
                              seleccion: $busqueda.consulta.ambito, etiquetaAccesible: TextosRevision.t("buscar.ambito"))
                    .fixedSize()
                Spacer(minLength: Estilo.espacioControl)
                boton(.cerrar, "buscar.cerrar", alCerrar)
            }
            HStack(spacing: Estilo.espacioControl) {
                estado
                Spacer(minLength: Estilo.espacioControl)
                Button { mostrandoDonde = true } label: { Text(TextosRevision.t("buscar.donde")) }
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .disabled(busqueda.resultado.total == 0)
                    .popoverBrida(isPresented: $mostrandoDonde) { listaDonde }
                // ⌘G y ⇧⌘G los atiende la tabla, también con el teclado en el campo: con uno en cada botón, SwiftUI los confunde.
                boton(.ordenAscendente, "buscar.anterior") { alMover(-1) }
                    .disabled(!busqueda.puedeMoverse)
                boton(.ordenDescendente, "buscar.siguiente") { alMover(1) }
                    .disabled(!busqueda.puedeMoverse)
            }
        }
        .padding(.horizontal, Estilo.espacioTarjeta)
        .padding(.vertical, Estilo.espacioControl)
        .background(Estilo.relleno)
    }

    private func boton(_ icono: IconoBrida, _ clave: String, _ accion: @escaping () -> Void) -> some View {
        Button(action: accion) { IconoPixel(icono) }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .tooltipBrida(TextosRevision.t(clave))
            .accessibilityLabel(TextosRevision.t(clave))
    }

    // MARK: Campo

    private var campo: some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(.buscar)
                .foregroundStyle(Estilo.iconoTerciario)
                .accessibilityHidden(true)
            CampoTextoNativoBrida(
                texto: $busqueda.consulta.texto,
                indicacion: TextosRevision.t("buscar.indicacion"),
                identificador: "buscar.codigo",
                puente: puente,
                tamano: 12,
                focoPedido: busqueda.focoPedido,
                alCambiarFoco: { activo in
                    enfocado = activo
                    if activo, busqueda.focoPedido { busqueda.focoPedido = false }
                },
                alEnviar: { enviar(1) },
                alCancelar: { alCerrar() },
                alEnviarConModificadores: { modificadores in enviar(modificadores.contains(.shift) ? -1 : 1) }
            )
            .accessibilityLabel(TextosRevision.t("buscar.indicacion"))
            .menuEdicionBrida { busqueda.focoPedido = true }
            if !busqueda.consulta.texto.isEmpty {
                Button {
                    busqueda.consulta.texto = ""
                    busqueda.focoPedido = true
                } label: {
                    IconoPixel(.borrarTexto)
                        .foregroundStyle(Estilo.textoSecundario)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(EstiloBotonPlanoBrida())
                .tooltipBrida(TextosRevision.t("buscar.borrar"))
                .accessibilityLabel(TextosRevision.t("buscar.borrar"))
            }
        }
        .padding(.horizontal, Estilo.espacioControl)
        .frame(minHeight: 32)
        .frame(maxWidth: 320)
        .background(Estilo.superficie)
        .overlay {
            Rectangle().strokeBorder(enfocado ? Estilo.acento : Estilo.linea, lineWidth: enfocado ? 2 : 1)
        }
    }

    /// Retorno va a la siguiente y Mayúsculas con Retorno a la anterior. Si el campo muestra algo que aún no ha
    /// llegado al modelo, se publica primero y ya lo llevará la búsqueda al primer resultado.
    private func enviar(_ paso: Int) {
        let escrito = puente.valorActual() ?? busqueda.consulta.texto
        guard escrito == busqueda.consulta.texto else {
            busqueda.consulta.texto = escrito
            return
        }
        alMover(paso)
    }

    // MARK: Lo encontrado

    @ViewBuilder private var estado: some View {
        HStack(spacing: Estilo.espacioControl) {
            if let error = busqueda.error {
                texto(TextosRevision.t(error == .tardaDemasiado ? "buscar.tarda-demasiado" : "buscar.expresion-invalida"), Estilo.estadoError)
            } else if busqueda.tarda {
                texto(TextosRevision.t("buscar.buscando"), Estilo.textoSecundario)
            } else if let seleccion = busqueda.seleccion, let actual = busqueda.actual {
                texto(TextosRevision.t("buscar.posicion", FormatoNumeros.entero(seleccion + 1), FormatoNumeros.entero(busqueda.resultado.total)), Estilo.texto)
                    .monospacedDigit()
                    .layoutPriority(1)
                texto(sitio(actual), Estilo.textoSecundario).truncationMode(.middle)
                if busqueda.resultado.truncado {
                    aviso(TextosRevision.t("buscar.truncadas", FormatoNumeros.entero(MotorBusquedaRevision.topeGuardadas)))
                }
            } else if !busqueda.consulta.texto.isEmpty, !busqueda.buscando {
                texto(TextosRevision.t("buscar.sin-resultados"), Estilo.textoSecundario)
            }
            if busqueda.sinLeer > 0 {
                aviso(busqueda.consulta.ambito == .archivo ? TextosRevision.t("buscar.recortado")
                    : fallo.map { TextosRevision.t("buscar.no-se-lee", FormatoNumeros.entero(busqueda.sinLeer), $0) }
                    ?? TextosRevision.t("buscar.sin-leer", FormatoNumeros.entero(busqueda.sinLeer)))
                Button(TextosRevision.t(leyendo ? "buscar.leyendo" : "buscar.leer"), action: alLeer)
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .disabled(leyendo)
            }
        }
        .frame(minHeight: Estilo.altoControl)
    }

    private func texto(_ cadena: String, _ color: Color) -> some View {
        Text(cadena).font(Estilo.mono(12)).foregroundStyle(color).lineLimit(1)
    }

    private func aviso(_ cadena: String) -> some View {
        HStack(spacing: Estilo.espacioMicro) {
            IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
            texto(cadena, Estilo.textoSecundario)
        }
        .tooltipBrida(cadena)
    }

    private func sitio(_ coincidencia: CoincidenciaRevision) -> String {
        let linea = TextosRevision.t(coincidencia.sitio.lado == .antes ? "buscar.linea-antes" : "buscar.linea",
                                     FormatoNumeros.entero(coincidencia.sitio.numero))
        guard busqueda.consulta.ambito == .todos else { return linea }
        return TextosRevision.t("buscar.sitio", PresentacionComentario.nombreVisible(coincidencia.ruta), linea)
    }

    // MARK: Dónde

    private var listaDonde: some View {
        ScrollViewReader { lector in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Por posición: pueden ser cien mil, y darles nombre a todas costaría más que enseñarlas.
                    ForEach(0..<busqueda.resultado.coincidencias.count, id: \.self) { n in fila(n) }
                }
            }
            .barrasBrida()
            .onAppear { if let elegida = busqueda.seleccion { lector.scrollTo(elegida, anchor: .center) } }
        }
        .frame(width: 440, height: 320)
        .background(Estilo.superficieOpaca)
    }

    private static func senalado(_ trozo: FragmentoCoincidencia) -> AttributedString {
        var hallado = AttributedString(trozo.hallado)
        hallado.foregroundColor = Estilo.acento
        hallado.underlineStyle = .single
        return AttributedString(trozo.delante) + hallado + AttributedString(trozo.detras)
    }

    @ViewBuilder private func fila(_ n: Int) -> some View {
        // La lista puede quedarse abierta un instante con menos coincidencias.
        if busqueda.resultado.coincidencias.indices.contains(n) {
            let coincidencia = busqueda.resultado.coincidencias[n], esActual = n == busqueda.seleccion
            let trozo = FragmentoCoincidencia(coincidencia)
            Button {
                mostrandoDonde = false
                alElegir(n)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    texto(sitio(coincidencia), esActual ? Estilo.acento : Estilo.textoSecundario).truncationMode(.middle)
                    Text(Self.senalado(trozo))
                        .font(Estilo.codigo(12)).foregroundStyle(Estilo.texto).lineLimit(1)
                }
                .padding(.horizontal, Estilo.espacioControl)
                .padding(.vertical, Estilo.espacioMicro)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .accessibilityLabel("\(sitio(coincidencia)). \(trozo.entero)")
            .accessibilityAddTraits(esActual ? .isSelected : [])
        }
    }
}

/// Lo encontrado con algo de lo que tiene alrededor.
nonisolated struct FragmentoCoincidencia: Equatable {
    let delante, hallado, detras: String
    var entero: String { delante + hallado + detras }

    init(_ coincidencia: CoincidenciaRevision) {
        let letras = Array(coincidencia.texto), rango = coincidencia.rango.clamped(to: 0..<letras.count)
        let desde = max(0, rango.lowerBound - 24)
        delante = (desde > 0 ? "…" : "") + String(letras[desde..<rango.lowerBound].drop { $0 == " " })
        hallado = String(letras[rango].prefix(200))
        detras = String(letras[rango.upperBound...].prefix(80))
    }
}
