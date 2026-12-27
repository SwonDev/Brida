//
//  VistaImportacionX.swift — cómo va la importación de marcadores de X y cómo acabó
//

import GestorModelosCore
import SwiftUI

struct VistaImportacionX: View {
    let importador: ImportadorMarcadoresX
    /// Lleva a la lista de lo guardado; `nil` si ya se está en ella.
    var alVerGuardados: (() -> Void)?
    /// Enseña las que ya no están en X.
    var alVerFuera: (() -> Void)?
    /// Abre la página de entrar en X; `nil` si ya se está en el navegador.
    var alEntrar: (() -> Void)?

    var body: some View {
        switch importador.estado {
        case .inactivo:
            EmptyView()
        case .abriendo, .trayendo:
            banda(insignia: TextosZona02e.t(importador.estado == .abriendo ? "x.marcadores.abriendo"
                                                : importador.entera ? "x.fuera.comprobando" : "x.marcadores.trayendo"),
                  tono: .trabajando, ayuda: TextosZona02e.t("x.marcadores.sigue")) {
                Button(TextosZona02e.t("x.marcadores.parar")) { importador.parar() }
                    .buttonStyle(.bridaSecundario)
            }
        case let .esperando(hora):
            banda(insignia: TextosZona02e.t("x.marcadores.esperando", FormatoNumeros.hora(hora)),
                  tono: .pausa, ayuda: TextosZona02e.t("x.marcadores.esperando-ayuda")) {
                Button(TextosZona02e.t("x.marcadores.seguir-ya")) { importador.seguir() }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02e.t("x.marcadores.parar")) { importador.parar() }
                    .buttonStyle(.bridaSecundario)
            }
        case let .terminado(final):
            let lectura = Self.lectura(final, comprobadas: importador.entera ? importador.cuenta : nil, aqui: alEntrar == nil)
            banda(insignia: lectura.titulo, tono: lectura.tono, ayuda: lectura.ayuda) {
                if let alVerGuardados, importador.cuenta.vistas > 0 {
                    Button(TextosZona02e.t("x.marcadores.ver"), action: alVerGuardados)
                        .buttonStyle(.bridaSecundario)
                }
                if importador.cuenta.fuera ?? 0 > 0, let alVerFuera {
                    Button(TextosZona02e.t("x.fuera.verlas"), action: alVerFuera).buttonStyle(.bridaPrimario)
                }
                if final == .sinSesion, let alEntrar {
                    Button(TextosZona02e.t("x.marcadores.entrar"), action: alEntrar).buttonStyle(.bridaPrimario)
                }
                Button(TextosBrida.texto("x.buzon.entendido", respaldo: "Entendido")) { importador.descartar() }
                    .buttonStyle(.bridaSecundario)
            }
        }
    }

    private func banda(insignia: String, tono: InsigniaBrida.Tono, ayuda: String?,
                       @ViewBuilder acciones: () -> some View) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                InsigniaBrida(insignia, tono: tono)
                if importador.cuenta.vistas > 0 {
                    Text(Self.recuento(importador.cuenta))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.texto).monospacedDigit()
                }
                if let ayuda {
                    Text(ayuda)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            acciones()
        }
        .margenCaja(Estilo.espacioTarjeta)
        .cajaBrida()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("importacion-marcadores-x")
    }

    static func recuento(_ cuenta: ImportadorMarcadoresX.Cuenta) -> String {
        var partes = [TextosZona02e.t("x.marcadores.nuevos", FormatoNumeros.entero(cuenta.nuevas)),
                      TextosZona02e.t("x.marcadores.conocidos", FormatoNumeros.entero(cuenta.conocidas))]
        if let fuera = cuenta.fuera {
            partes.append(TextosZona02e.t("x.fuera.cuantas", FormatoNumeros.entero(fuera)))
        }
        if cuenta.quitadas > 0 {
            partes.append(TextosZona02e.t("x.marcadores.quitadas", FormatoNumeros.entero(cuenta.quitadas)))
        }
        if cuenta.sinLeer > 0 {
            partes.append(TextosZona02e.t("x.marcadores.sin-leer", FormatoNumeros.entero(cuenta.sinLeer)))
        }
        return partes.joined(separator: " · ")
    }

    /// `comprobadas`: lo contado si se buscaban las que ya no están en X. `aqui`: la página para entrar está justo debajo.
    static func lectura(_ final: ImportadorMarcadoresX.Final, comprobadas: ImportadorMarcadoresX.Cuenta? = nil,
                        aqui: Bool = true) -> (titulo: String, ayuda: String?, tono: InsigniaBrida.Tono) {
        func t(_ clave: String) -> String { TextosZona02e.t("x.marcadores.\(clave)") }
        if final == .completa, let comprobadas {
            return switch comprobadas.fuera {
            case nil: (TextosZona02e.t("x.fuera.sin-comparar"), TextosZona02e.t("x.fuera.sin-comparar-ayuda"), .aviso)
            case 0: (TextosZona02e.t("x.fuera.ninguna"), nil, .activo)
            default: (TextosZona02e.t("x.fuera.comprobadas"), TextosZona02e.t("x.fuera.comprobadas-ayuda"), .activo)
            }
        }
        return switch final {
        case .completa: (t("completa"), nil, .activo)
        case .parada: (t("parada"), t("parada-ayuda"), .pausa)
        case .interrumpida: (t("interrumpida"), t("interrumpida-ayuda"), .aviso)
        case .salio: (t("salio"), t("salio-ayuda"), .aviso)
        case .sinSesion: (t("sin-sesion"), t(aqui ? "sin-sesion-ayuda" : "sin-sesion-boton"), .aviso)
        case .vacia: (t("vacia"), t("vacia-ayuda"), .aviso)
        case .estructura: (t("estructura"), t("estructura-ayuda"), .error)
        case .sinRespuesta: (t("fallo"), t("sin-respuesta"), .error)
        case let .fallo(causa): (t("fallo"), causa, .error)
        }
    }
}
