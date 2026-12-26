//
//  AlmacenesEstudioDePrueba.swift — un Estudio con su propia carpeta
//
//  Los almacenes compartidos guardan el borrador, la cola, los estilos y el glosario en la carpeta del proceso, que es
//  de todas las pruebas: una pantalla montada con ellos enseña lo que dejó otra.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore

extension AlmacenEstudio {
    static func propio(en raiz: URL, cliente: BackendCliente = BackendCliente(ejecutor: EjecutorDoble { _ in nil })) -> AlmacenEstudio {
        let datos = raiz.appendingPathComponent("estudio-\(UUID().uuidString)", isDirectory: true)
        return AlmacenEstudio(
            cliente: cliente, raizGaleria: raiz, firmador: FirmadorFalsoBrida(), deshacer: PilaDeshacer(),
            estilos: AlmacenEstilosEstudio(soloMemoria: true), glosarioPrompt: AlmacenGlosarioPrompt(soloMemoria: true),
            repositorioColaEstudio: RepositorioColaEstudio(directorio: datos.appendingPathComponent("cola")),
            almacenRecuperacion: AlmacenRecuperacionEstudio(directorio: datos.appendingPathComponent("recuperacion")),
            preferenciasPrompt: PreferenciasPromptEstudioMemoria())
    }
}

extension AlmacenesEstudio {
    @MainActor
    static func propios(en raiz: URL, cliente: BackendCliente) -> AlmacenesEstudio {
        let estudio = AlmacenEstudio.propio(en: raiz, cliente: cliente)
        return AlmacenesEstudio(
            estudio: estudio, texto: AlmacenTextoEstudio(cliente: cliente),
            voz: AlmacenEstudioVoz(cliente: cliente, raizGaleria: raiz, firmador: FirmadorFalsoBrida(), estilos: estudio.estilos,
                                   leerVocesDelMac: { [] }),
            tresD: AlmacenEstudio3D(cliente: cliente, raizGaleria: raiz, firmador: FirmadorFalsoBrida(), estilos: estudio.estilos))
    }
}
