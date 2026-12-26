//
//  BorrarDelDiscoVista.swift — borrar un repositorio de la caché que ningún modelo del catálogo representa
//
//  Un modelo sin motor propio, lo que queda de uno, o el borrador y la visión de otro. Usa la limpieza con huella y
//  firma: dice cuánto ocupa, adónde va y qué se pierde, y no borra lo que usa un motor o un modelo del catálogo.
//

import GestorModelosCore
import SwiftUI

struct RepositorioPorBorrar: Identifiable, Equatable {
    let repo: String
    var id: String { repo }
}

struct BorrarDelDiscoVista: View {
    let repo: String
    let alBorrar: () -> Void
    @State private var limpieza: AlmacenLimpieza
    @Environment(\.cerrarBrida) private var cerrar

    init(repo: String, cliente: BackendCliente, firmador: any FirmadorConfirmacionesBrida, alBorrar: @escaping () -> Void) {
        self.repo = repo
        self.alBorrar = alBorrar
        _limpieza = State(initialValue: AlmacenLimpieza(cliente: cliente, firmador: firmador, repos: [repo]))
    }

    init(repo: String, limpieza: AlmacenLimpieza) {
        self.repo = repo
        alBorrar = {}
        _limpieza = State(initialValue: limpieza)
    }

    var body: some View {
        let punto = PresentacionBorrado(limpieza)
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(verbatim: NombreModelo.visible(repo).nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .tooltipBrida(repo)
            switch punto {
            case .comprobando:
                nota(TextosZona02d.t("espacio.preparando"))
            case let .bloqueado(motivo):
                Text(motivo).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            case let .porConfirmar(elemento, destino, _, _):
                FilaClaveValor(TextosZona02d.t("espacio.borrar-ocupa"), FormatoNumeros.bytes(siSeSabe: elemento.bytes), anchoClave: 104)
                if let pierde = elemento.pierde { nota(pierde) }
                if let destino { nota(destino) }
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02d.t(punto.bloqueado ? "comun.cerrar" : "comun.cancelar"), role: .cancel) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                    .disabled(limpieza.ejecutandoLimpieza)
                if case let .porConfirmar(_, _, huella, papelera) = punto {
                    Button(limpieza.ejecutandoLimpieza ? TextosZona02d.t("espacio.liberando") : TextosZona02d.t("espacio.borrar")) {
                        Task { await borrar(huella) }
                    }
                    .buttonStyle(EstiloBotonBrida(tipo: papelera ? .primario : .destructivo))
                    .disabled(limpieza.ejecutandoLimpieza)
                }
            }
        }
        .frame(minWidth: 420, maxWidth: 560, alignment: .leading)
        .task { if limpieza.fase == .inicial { await limpieza.prepararTodo() } }
    }

    private func nota(_ texto: String) -> some View {
        Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
    }

    private func borrar(_ huella: String) async {
        await limpieza.ejecutarLimpieza(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.limpiezaEjecutar.rawValue, huella: huella))
        guard limpieza.ejecucion?.borrados?.isEmpty == false else { return }
        alBorrar()
        cerrar()
    }
}

/// En qué punto está el borrado. Sin vista, para poder probarlo.
enum PresentacionBorrado: Equatable {
    case comprobando
    case bloqueado(String)
    case porConfirmar(ElementoLimpiezaContrato, destino: String?, huella: String, papelera: Bool)

    var bloqueado: Bool {
        if case .bloqueado = self { return true }
        return false
    }

    @MainActor
    init(_ limpieza: AlmacenLimpieza) {
        if let motivo = limpieza.ejecucionErrorTexto ?? limpieza.ejecucion?.omitidos?.first?.motivo {
            self = .bloqueado(motivo)
        } else if case let .fallo(motivo) = limpieza.fase {
            self = .bloqueado(motivo)
        } else if case let .fallo(motivo) = limpieza.faseSeleccion {
            self = .bloqueado(motivo)
        } else if let preparada = limpieza.preparacionSeleccion, let huella = preparada.confirmacion?.huella,
                  let elemento = preparada.seleccion?.elementos?.first ?? limpieza.elementosSeleccionados.first {
            self = .porConfirmar(elemento, destino: preparada.seleccion?.destino, huella: huella, papelera: preparada.papelera == true)
        } else if let motivo = limpieza.respuesta?.elementos.first(where: { !$0.ejecutable })?.motivoNoEjecutable {
            self = .bloqueado(TextosZona02d.t("espacio.borrar-no", motivo))
        } else {
            self = .comprobando
        }
    }
}
