//
//  ContratoPiezasComunesTests.swift — contrato compartido de títulos, ayuda, estados,
//  vacíos, errores y divulgación progresiva.
//
//  Comprueba las reglas puras y el copy real de la matriz y del catálogo de
//  vacíos vivos. No abre ventana ni consulta el backend.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Contrato UI compartido", .estadoDePruebaPropio)
@MainActor
struct ContratoPiezasComunesTests {
    @Test("Título: de una a tres palabras y sin jerga interna")
    func titulos() {
        #expect(ContratoUX.tituloValido("Inicio"))
        #expect(ContratoUX.tituloValido("Búsqueda semántica"))
        #expect(ContratoUX.tituloValido("Estudio · Imagen"))
        #expect(!ContratoUX.tituloValido(""))
        #expect(!ContratoUX.tituloValido("Un título con demasiadas palabras"))
        #expect(!ContratoUX.tituloValido("B28"))
    }

    @Test("Ayuda: una frase de hasta 70 columnas y sin jerga interna")
    func ayudas() {
        #expect(ContratoUX.ayudaValida("70 GB · Presión normal"))
        #expect(ContratoUX.ayudaValida("Busca por significado en inventario, catálogo y actividad."))
        #expect(ContratoUX.ayudaValida("Una frase con su punto final."))
        #expect(!ContratoUX.ayudaValida(""))
        #expect(!ContratoUX.ayudaValida("Primera frase. Segunda frase."))
        #expect(!ContratoUX.ayudaValida(String(repeating: "a", count: ContratoUX.maximoColumnasAyuda + 1)))
        #expect(!ContratoUX.ayudaValida("El registro B28 no respondió."))
        #expect(!ContratoUX.ayudaValida("Abre almacen_estudio.py y revisa."))
        #expect(!ContratoUX.ayudaValida("Id 3f2a9c0d8e7b6a54f3e2d1c0b9a8f7e6."))
    }

    @Test("El aviso del tope conserva el texto decidido y cumple la regla de ayuda")
    func avisoTopeCumpleElContrato() {
        let aviso = RestauracionBrida.textoTopeTrabajo
        #expect(aviso == "Máximo 8 ventanas: cierra una para abrir otra.",
                "El aviso del tope es el literal que decidió el usuario")
        #expect(ContratoUX.ayudaValida(aviso),
                "Es una sola frase (dos puntos y punto final): no necesita bypass")
    }

    @Test("Valor, unidad y estado en una línea, no una oración")
    func valorConEstado() {
        #expect(ContratoUX.valorConEstado("70 GB", "Presión normal") == "70 GB · Presión normal")
    }

    @Test("Cada celda de la matriz respeta título, ayuda, acción y error")
    func matrizCompleta() {
        for celda in MatrizEstados.todas {
            #expect(ContratoUX.tituloValido(celda.titulo), "\(celda.id): título «\(celda.titulo)»")
            if celda.tipo == .seccion {
                #expect(celda.tituloVacio?.isEmpty == false, "\(celda.id): vacío sin título")
                #expect(celda.tituloVacio?.localizedCaseInsensitiveCompare(celda.titulo) != .orderedSame,
                        "\(celda.id): el vacío repite el título de la sección")
            }
            #expect(ContratoUX.ayudaValida(celda.causaVacia), "\(celda.id): ayuda «\(celda.causaVacia)»")
            #expect(celda.accionVaciaEfectiva?.isEmpty == false, "\(celda.id): vacío sin acción")
            #expect(ContratoUX.ayudaValida(celda.causaError), "\(celda.id): error «\(celda.causaError)»")
            #expect(!celda.detalleError.isEmpty, "\(celda.id): error sin detalle plegado")
        }
    }

    @Test("Los vacíos con guía no repiten icono y su ayuda es válida")
    func vaciosGuiados() {
        let iconos = TextosVacioSeccion.iconosVacios
        #expect(Set(iconos).count == iconos.count)
        for id in ["favoritos", "cuentas", "harnesses", "hf", "semantica"] {
            guard let texto = TextosVacioSeccion.paraSeccion(id) else {
                Issue.record("\(id): falta el texto del vacío")
                continue
            }
            #expect(!texto.titulo.isEmpty, "\(id): vacío sin título")
            #expect(ContratoUX.ayudaValida(texto.causa), "\(id): ayuda «\(texto.causa)»")
        }
        #expect(TextosVacioSeccion.favoritos.accion == "Explorar modelos")
        #expect(TextosVacioSeccion.semantica.sinAccion)
    }

    @Test("Las descripciones de sección caben en una ayuda de 70 columnas y no repiten el título")
    func descripcionesDeSeccion() {
        for seccion in Seccion.todas {
            #expect(ContratoUX.ayudaValida(seccion.vacioDescripcion),
                    "\(seccion.id): «\(seccion.vacioDescripcion)»")
            #expect(seccion.vacioTitulo.localizedCaseInsensitiveCompare(seccion.titulo) != .orderedSame,
                    "\(seccion.id): el vacío repite el título")
        }
    }

    @Test("La ayuda de cabecera se normaliza, no repite el título y no oculta el detalle")
    func ayudaSinDuplicarCabecera() {
        #expect(TextoCabeceraBrida.ayuda(ayuda: " Inventario ", titulo: "inventario") == nil)
        #expect(TextoCabeceraBrida.ayuda(ayuda: "  ", titulo: "Inventario") == nil)
        #expect(TextoCabeceraBrida.ayuda(ayuda: "  12   modelos  ", titulo: "Inventario") == "12 modelos")
        #expect(TextoCabeceraBrida.detalle("12 modelos", titulo: "Inventario", ayuda: "12 modelos") == nil)
        #expect(TextoCabeceraBrida.detalle("Origen de los datos", titulo: "Inventario", ayuda: "12 modelos")
                == "Origen de los datos")
    }

    @Test("La cabecera estrecha conserva el estado compacto y la amplia su lectura completa")
    func lecturaCompactaDeCabecera() {
        #expect(TextoCabeceraBrida.lectura(lectura: "2 preparadas · 1 actualización manual",
                                           compacta: "1 actualización manual",
                                           cabeceraCorta: true) == "1 actualización manual")
        #expect(TextoCabeceraBrida.lectura(lectura: "2 preparadas · 1 actualización manual",
                                           compacta: "1 actualización manual",
                                           cabeceraCorta: false) == "2 preparadas · 1 actualización manual")
        #expect(TextoCabeceraBrida.lectura(lectura: "Revisando actualizaciones…",
                                           compacta: nil,
                                           cabeceraCorta: true) == nil)
    }

    @Test("Cada tono de insignia comunica el estado con su icono, sin repetirlo")
    func iconoInsigniaPorEstado() {
        let iconos = InsigniaBrida.Tono.allCases.map { InsigniaBrida("Estado", tono: $0).icono }
        #expect(Set(iconos).count == InsigniaBrida.Tono.allCases.count)
        #expect(InsigniaBrida("Listo", tono: .activo).icono == .aplicado)
        #expect(InsigniaBrida("En curso", tono: .trabajando).icono == .enCurso)
        // La rueda es solo de lo que está pasando: un aviso o una versión nueva no están cargando.
        #expect(InsigniaBrida("3 correctas · 1 aviso", tono: .aviso).icono == .aviso)
        #expect(InsigniaBrida("Hay actualización", tono: .novedad).icono == .desactualizado)
        #expect(InsigniaBrida("En pausa", tono: .pausa).icono == .pausa)
        #expect(InsigniaBrida("Error", tono: .error).icono == .error)
        #expect(InsigniaBrida("Bloqueado", tono: .bloqueado).icono == .bloqueado)
        #expect(InsigniaBrida("Sin dato", tono: .desconocido).icono == .cabeDesconocido)
        #expect(InsigniaBrida("Estado forzado", tono: .prueba).icono == .informacion)
    }

    @Test("El distintivo de estado forzado solo aparece con argumentos de captura")
    func distintivoEstadoForzado() {
        #expect(!ContratoUX.hayEstadoForzado(en: []))
        #expect(!ContratoUX.hayEstadoForzado(
            en: ["Brida", "--seccion=inicio", "--apariencia=claro", "--almacen=/tmp/almacen"]))
        #expect(ContratoUX.hayEstadoForzado(en: ["Brida", "--estado=vacio"]))
        #expect(ContratoUX.hayEstadoForzado(en: ["Brida", "--condicion=red"]))
        #expect(ContratoUX.hayEstadoForzado(en: ["Brida", "--error-simulado=decodificacion"]))
        #expect(ContratoUX.etiquetaEstadoForzado == "Estado forzado")
        let cabecera = DatosCabecera(subtitulo: "sub", lectura: nil,
                                     demostracion: true, estadoForzado: true)
        #expect(cabecera.estadoForzado)
    }

    @Test("El detalle del error forzado es seguro y la redacción quita rutas y claves")
    func detalleErrorForzado() throws {
        let celda = try #require(MatrizEstados.celda("cuentas"))
        #expect(celda.detalleError.contains("Captura forzada"))
        let crudo = "\(celda.detalleError) token=sk-1234567890abcdef "
            + "/Users/usuario-prueba/Library/clave.txt hf_abcdefghijklmnopqrstuvwxyz"
        let limpio = DiagnosticoBrida.redactar(
            crudo, usuario: "usuario-prueba", carpetaPersonal: "/Users/usuario-prueba")
        #expect(!limpio.contains("sk-1234567890abcdef"))
        #expect(!limpio.contains("/Users/usuario-prueba"))
        #expect(!limpio.contains("hf_abcdefghijklmnopqrstuvwxyz"))
        #expect(limpio.contains("Captura forzada"))
    }

    @Test("Contraste AA de los tokens del contrato en claro y oscuro")
    func contrasteTokensContrato() {
        let pares: [(String, Color, Color, Double, String)] = [
            ("Insignia activo", Estilo.estadoActivo, Estilo.fondo, 4.5, "11 pt"),
            ("Insignia trabajando", Estilo.textoEnfasis, Estilo.fondo, 4.5, "11 pt"),
            ("Insignia aviso", Estilo.estadoTrabajando, Estilo.fondo, 4.5, "11 pt"),
            ("Insignia novedad", Estilo.acento, Estilo.fondo, 4.5, "11 pt"),
            ("Insignia error", Estilo.estadoError, Estilo.fondo, 4.5, "11 pt"),
            ("Insignia desconocido", Estilo.estadoDesconocido, Estilo.fondo, 4.5, "11 pt"),
            ("Insignia estado forzado", Estilo.estadoTrabajando, Estilo.fondo, 4.5, "11 pt"),
            ("Cabecera · título", Estilo.texto, Estilo.fondo, 3.0, "48 pt"),
            ("Cabecera · ayuda", Estilo.textoSecundario, Estilo.fondo, 4.5, "12 pt"),
            ("Vacío · título", Estilo.texto, Estilo.fondo, 4.5, "17 pt"),
            ("Vacío · causa", Estilo.textoCuerpo, Estilo.fondo, 4.5, "13 pt"),
            ("Vacío · acción", Estilo.texto, Estilo.fondo, 4.5, "12 pt"),
            ("Error · título", Estilo.estadoError, Estilo.fondo, 4.5, "17 pt"),
            ("Error · causa", Estilo.textoCuerpo, Estilo.fondo, 4.5, "13 pt"),
            ("Error · detalle", Estilo.textoCuerpo, Estilo.fondo, 4.5, "11 pt"),
            ("Error · diagnóstico", Estilo.texto, Estilo.fondo, 4.5, "12 pt"),
        ]
        var filas = ["| Token | Claro | Oscuro | Mínimo |", "|---|---:|---:|---:|"]
        var fallos: [String] = []
        for (nombre, texto, fondo, minimo, tamano) in pares {
            let claro = ContrasteTokensTests.razon(
                ContrasteTokensTests.rgb(texto, oscuro: false),
                ContrasteTokensTests.rgb(fondo, oscuro: false))
            let oscuro = ContrasteTokensTests.razon(
                ContrasteTokensTests.rgb(texto, oscuro: true),
                ContrasteTokensTests.rgb(fondo, oscuro: true))
            if claro < minimo { fallos.append("\(nombre) claro \(claro)") }
            if oscuro < minimo { fallos.append("\(nombre) oscuro \(oscuro)") }
            filas.append(String(format: "| %@ (%@) | %.2f:1 | %.2f:1 | %.1f:1 |",
                                nombre, tamano, claro, oscuro, minimo))
        }
        print(filas.joined(separator: "\n"))
        #expect(fallos.isEmpty, "\(fallos)")
    }

    @Test("El vacío vincula ayuda, icono, detalle y recuperación")
    func contratoVacio() {
        var ejecuciones = 0
        let contrato = ContratoVacioBrida(
            titulo: "Sin resultados",
            ayuda: "Añade un modelo para empezar.",
            icono: .inventario,
            accion: AccionEstadoBrida("Añadir modelo") { ejecuciones += 1 },
            detalleProgresivo: "La lista se actualizará al guardar el modelo."
        )
        let estado = EstadoSinDatos(vacio: contrato)

        #expect(estado.titulo == "Sin resultados")
        #expect(estado.causa == "Añade un modelo para empezar.")
        #expect(estado.icono == .inventario)
        #expect(estado.accion == "Añadir modelo")
        #expect(estado.detalleProgresivo == "La lista se actualizará al guardar el modelo.")
        estado.refrescar?()
        #expect(ejecuciones == 1)
    }

    @Test("El error exige una acción vinculada y conserva los detalles plegados")
    func contratoErrorAccionable() {
        var ejecuciones = 0
        let estado = EstadoSinDatos(
            titulo: "No se pudo leer",
            causa: "Comprueba la conexión.",
            accion: AccionEstadoBrida("Volver a intentar") { ejecuciones += 1 },
            detalle: "error interno redactado",
            detalleProgresivo: "La última lectura fue hace un minuto."
        )

        #expect(estado.esError)
        #expect(estado.accion == "Volver a intentar")
        #expect(estado.detalleProgresivo == "La última lectura fue hace un minuto.")
        estado.refrescar?()
        #expect(ejecuciones == 1)
    }
}
