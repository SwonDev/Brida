//
//  AlmacenApp+Motores.swift — extensión propia para el inventario de motores
//
//  Lecturas bajo demanda (`motores` motores, medidas, `benchmark-multimedia`
//  multimedia y uso). Sin temporizador ni sondeo: la vista pide estos datos al
//  aparecer y con el botón «Actualizar».
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    public func cargarMotores() async {
        await cargarCatalogoMotores(conComplementos: true)
    }

    /// Comprobación de primera ejecución: solo consulta el catálogo, sin esperar
    /// las curvas ni las métricas complementarias de la sección Motores.
    public func cargarCatalogoMotores() async {
        await cargarCatalogoMotores(conComplementos: false)
    }

    private func cargarCatalogoMotores(conComplementos: Bool) async {
        if motoresCatalogo.valor == nil { motoresCatalogo.fase = .cargando } else { motoresCatalogo.refrescando = true }
        motoresCatalogo.detalle = nil
        if conComplementos, usoMotores.valor == nil { usoMotores.fase = .cargando }
        do {
            let respuesta = try await motoresRecientes.nueva { [cliente] in try await cliente.motores() }
            registrarLectura()
            let marca = MarcaFrescura.desde(
                texto: respuesta.capturado, fuente: "modelos-control motores", tipo: .lecturaViva)
            motoresCatalogo.valor = respuesta
            motoresCatalogo.marca = marca
            motoresCatalogo.fase = respuesta.motores.isEmpty
                ? .vacio : (marca.esObsoleta(ahora: ahora()) ? .obsoleto : .listo)
            confirmarVivo(&motoresCatalogo)
            MedicionArranque.registrar("datos-listos", seccion: "motores", origen: "vivo")
            actualizarInstantanea { $0.motores = MotoresSeguroDTO(respuesta) }

            guard conComplementos else { return }
            // Una vez visible el catálogo, las lecturas complementarias corren juntas;
            // ninguna mantiene ocupada la vista ni retrasa las otras.
            async let curvas = try? await cliente.curvas()
            async let multimedia = try? await cliente.benchmarkMultimedia()
            async let uso: Void = await cargarUsoMotores()
            (curvasMotores, benchmarkMultimediaMotores) = await (curvas, multimedia)
            await uso
        } catch {
            aplicarFalloVivo(&motoresCatalogo, error: error)
            if conComplementos { usoMotores.fase = .error(Self.textoMotores(error)) }
        }
    }

    public func cargarUsoMotores() async {
        do {
            let uso = try await cliente.uso()
            registrarLectura()
            usoMotores.valor = uso
            usoMotores.fase = uso.filas.isEmpty ? .vacio : .listo
        } catch {
            usoMotores.fase = .error(Self.textoMotores(error))
            usoMotores.detalle = String(describing: error)
        }
    }

    private static func textoMotores(_ error: Error) -> String {
        if let backend = error as? ErrorBackend, case let .fallo(codigo, mensaje) = backend {
            return TextosZona02a.t("zona02a.almacenappmotoresswift.001", String(describing: (codigo)), String(describing: (mensaje)))
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("zona02a.almacenappmotoresswift.002")
            case .cancelado: return TextosZona02a.t("zona02a.almacenappmotoresswift.003")
            case .ordenDenegada: return TextosZona02a.t("zona02a.almacenappmotoresswift.004")
            default: return TextosZona02a.t("zona02a.almacenappmotoresswift.005")
            }
        }
        return TextosZona02a.t("zona02a.almacenappmotoresswift.005")
    }
}
