//
//  EstadoPorTarea.swift — lo compartido que cada prueba cambia, en su propia tarea
//
//  La app comparte entre pantallas el tema, el tamaño de texto, el menú, los avisos y
//  varios almacenes. Una prueba que los cambia recibe una copia ligada a su tarea; el
//  resto de pruebas y la app siguen viendo la de siempre.
//

import Foundation
import GestorModelosCore

/// Caja del tamaño de texto propio de una tarea.
nonisolated final class CajaTamanoTexto: @unchecked Sendable {
    var valor: Estilo.TamanoTexto

    init(_ valor: Estilo.TamanoTexto = .estandar) {
        self.valor = valor
    }
}

/// Copia propia de lo que la app comparte entre pantallas.
nonisolated final class EstadoDePrueba: @unchecked Sendable {
    let tema: TemaActivo
    let tamano: CajaTamanoTexto
    let iconos: AlmacenIconoRaster
    let estadoSoltar: EstadoSoltarBrida
    let peticionDocumentos: PeticionDocumentosBrida
    let enrutador: EnrutadorSoltarBrida
    let esperaDocumentos: EsperaDocumentos
    let registroEnvios: RegistroEnviosA
    let menu: PresentadorMenuBrida
    let contadorMovimiento: ContadorMovimiento
    let preferenciasCivitai: PreferenciasCivitai
    let preferenciasContenido: PreferenciasContenido
    let firma: FirmaBrida
    let ocupacion: OcupacionBrida

    @MainActor init() {
        tema = TemaActivo()
        tamano = CajaTamanoTexto()
        iconos = AlmacenIconoRaster()
        estadoSoltar = EstadoSoltarBrida()
        peticionDocumentos = PeticionDocumentosBrida()
        enrutador = EnrutadorSoltarBrida()
        esperaDocumentos = EsperaDocumentos()
        registroEnvios = RegistroEnviosA()
        menu = PresentadorMenuBrida()
        contadorMovimiento = ContadorMovimiento()
        preferenciasCivitai = PreferenciasCivitai(defaults: DefaultsDePrueba.nuevo())
        preferenciasContenido = PreferenciasContenido(defaults: DefaultsDePrueba.nuevo())
        firma = FirmaBrida.nuevaCompartida()
        ocupacion = OcupacionBrida()
    }
}

/// Estado propio de la tarea actual; vacío en la app y en las pruebas que no lo piden.
nonisolated enum EstadoPorTarea {
    @TaskLocal static var dePrueba: EstadoDePrueba?
}
