//
//  CableadoRecomendados.swift — de las acciones reales de la app al almacén de Recomendados
//
//  Un solo sitio conecta las acciones que cambian lo que se recomienda:
//  una descarga terminada instala el modelo, y cada generación del Estudio
//  (imagen, vídeo, música, voz, 3D) y cada turno del Chat registran su uso.
//  `AppEntry` llama a esta función al arrancar; las pruebas llaman a la misma
//  con instancias reales, de modo que lo que se prueba es lo que ejecuta la app.
//

import GestorModelosCore

@MainActor
enum CableadoRecomendados {
    /// Conecta los almacenes al `recomendados` compartido de la app.
    static func conectar(
        app: AlmacenApp,
        descargas: AlmacenDescargas,
        estudio: AlmacenEstudio,
        voz: AlmacenEstudioVoz,
        tresD: AlmacenEstudio3D
    ) {
        let recomendados = app.recomendados
        let registrarUso: (String?, String) -> Void = { repo, modalidad in
            recomendados.registrarUso(repo: repo, modalidad: modalidad)
        }
        descargas.alCompletarDescarga = { repo in recomendados.instalarModelo(repo: repo) }
        estudio.alRegistrarUso = registrarUso
        voz.alRegistrarUso = registrarUso
        tresD.alRegistrarUso = registrarUso
        AlmacenChatVLM.alInstalarUsoPorDefecto = registrarUso
    }
}
