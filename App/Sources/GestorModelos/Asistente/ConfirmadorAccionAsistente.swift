//
//  ConfirmadorAccionAsistente.swift — decide una confirmación pendiente del Asistente.
//
//  La app firma `brida-decision/v2|<id>|<herramienta>|<huella>|<expira_ms>|<decisión>` con su clave Ed25519 y
//  ejecuta `python3 -m brida_mcp confirmar <id> aprobar|cancelar` con la firma en hexadecimal por
//  stdin (nunca como argumento). La herramienta y la huella son las que el servidor puso en la
//  misma solicitud que la tarjeta muestra al usuario; el servidor las contrasta con la llamada real.
//
//  Las órdenes que el backend solo ejecuta firmadas llevan además, en la segunda línea de stdin, la misma
//  firma P-256 que pone la app cuando la persona pulsa el botón de esa acción en su sección.
//

import Foundation
import GestorModelosCore

nonisolated enum ErrorDecisionAsistente: Error, Equatable {
    case firmaNoGenerada(String)
    case servidorNoEjecutado
    case rechazada(String)
}

nonisolated struct ConfirmadorAccionAsistente: Sendable {
    let firmante: FirmanteDecisionEd25519
    let servidor: ServidorMCPBrida
    /// Intérprete de Python que ejecuta el paquete. Inyectable para las pruebas.
    let python: String
    let firmadorAcciones: any FirmadorConfirmacionesBrida

    init(firmante: FirmanteDecisionEd25519, servidor: ServidorMCPBrida, python: String? = nil,
         firmadorAcciones: any FirmadorConfirmacionesBrida = FirmaBrida.compartida) {
        self.firmante = firmante
        self.firmadorAcciones = firmadorAcciones
        self.servidor = servidor
        self.python = python ?? servidor.python
    }

    /// Igual que `ID_VALIDO` de brida_mcp/confirmaciones.py: `[A-Za-z0-9_-]{16,64}`. El id llega en un resultado
    /// de herramienta, así que se valida antes de firmarlo o pasarlo al CLI. Un `-` inicial es válido (token_urlsafe).
    static func idValido(_ id: String) -> Bool {
        (16...64).contains(id.count) && id.allSatisfy { caracter in
            caracter.isASCII && (caracter.isLetter || caracter.isNumber || caracter == "-" || caracter == "_")
        }
    }

    /// Nombre de herramienta que acepta el servidor: el suyo (`ui_filtrar`) o el de omp
    /// (`mcp__brida_ui_filtrar`, que la app quita antes de firmar). Vacío o con caracteres raros no se firma.
    static func herramientaFirmable(_ herramienta: String?) -> String? {
        guard var base = herramienta, !base.isEmpty else { return nil }
        if base.hasPrefix("mcp__brida_") { base = String(base.dropFirst("mcp__brida_".count)) }
        guard !base.isEmpty, base.count <= 64 else { return nil }
        return base.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") } ? base : nil
    }

    /// La huella es el SHA-256 en hexadecimal minúscula que calcula `nucleo.huella`.
    /// `isHexDigit` también acepta los dígitos y letras de ancho completo (`０`, `ａ`), que no son
    /// ASCII: sin el filtro la app firmaría un mensaje que el servidor nunca verificará.
    static func huellaFirmable(_ huella: String?) -> String? {
        guard let huella, huella.count == 64 else { return nil }
        return huella.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase } ? huella : nil
    }

    /// Devuelve texto escrito por otros: páginas, fichas, publicaciones, documentos, registros o la pantalla de otra app. Puede
    /// llevar órdenes dirigidas al modelo.
    static func traeTextoDeFuera(_ llamada: String) -> Bool {
        herramientaFirmable(llamada).flatMap(CatalogoHerramientasBrida.herramienta)?.traeTextoDeFuera ?? false
    }

    /// Lo que se va a hacer con los datos exactos de la llamada, cada uno entero y en su línea. Los escribe el modelo: sin saltos,
    /// huecos ni caracteres invisibles, no pueden hacerse pasar por texto de Brida ni esconder lo que sigue.
    static func detallado(_ titulo: String, argumentos: String) -> String {
        guard let objeto = try? JSONSerialization.jsonObject(with: Data(argumentos.utf8)) as? [String: Any] else { return titulo }
        return detallado(titulo, objeto)
    }

    private static func detallado(_ titulo: String, _ datos: [String: Any]) -> String {
        let lineas = datos.filter { $0.key != "confirmacion_id" }.sorted { $0.key < $1.key }
            .map { "\($0.replacing("_", with: " ")): \(enUnaLinea($1))" }
        return ([titulo] + lineas).joined(separator: "\n")
    }

    private static func enUnaLinea(_ valor: Any) -> String {
        let texto = (valor as? String) ?? (try? JSONSerialization.data(withJSONObject: valor, options: [.fragmentsAllowed, .sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        let limpio = String(String.UnicodeScalarView(texto.unicodeScalars.map {
            [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) ? " " : $0
        }))
        return limpio.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// El efecto, y detrás los datos de la llamada que ni él ni el objetivo dicen: sin ellos, parar un servidor y reiniciarlo darían la
    /// misma tarjeta.
    static func conLoQueFalta(_ confirmacion: ConfirmacionPendienteAsistente, de datos: [String: Any]) -> String {
        let dicho = enUnaLinea(PresentacionAsistente.loQueHace(confirmacion))
        return detallado(confirmacion.impacto, datos.filter { !seLee(enUnaLinea($0.value), en: dicho) })
    }

    /// Suelto: «es» no se lee en «restaurar».
    private static func seLee(_ dato: String, en texto: String) -> Bool {
        texto.ranges(of: dato).contains { sitio in
            let antes = texto[..<sitio.lowerBound].last, despues = texto[sitio.upperBound...].first
            return ![antes, despues].contains { $0.map { $0.isLetter || $0.isNumber } ?? false }
        }
    }

    /// La herramienta de una petición que la app firma sin preguntar: el catálogo de la app, no el servidor, dice
    /// cuáles no destruyen nada, y la petición tiene que venir de la herramienta que se llamó. Encender un modelo solo pregunta si
    /// para eso se apaga otro: lo sabe el servidor, que entonces manda el efecto en vez de los datos de la llamada.
    static func esAutomatica(_ confirmacion: ConfirmacionPendienteAsistente, llamada: String) -> Bool {
        guard let nombre = herramientaFirmable(confirmacion.herramienta), nombre == herramientaFirmable(llamada),
              let herramienta = CatalogoHerramientasBrida.herramienta(nombre),
              let firma = confirmacion.firma, !confirmacion.porLoOido else { return false }
        let sinPreguntar = !herramienta.pideAprobacion
            || herramienta.preguntaSegunElEfecto && confirmacion.argumentos != nil && !confirmacion.porLoLeido
        return sinPreguntar && herramienta.firma.contains(firma.accion)
    }

    /// La firma que exige el backend, en una línea de JSON. Solo se firma una acción que el catálogo da a esa herramienta.
    private func firmarAccion(_ accion: AccionPorFirmarAsistente, de herramienta: String) async throws -> String {
        guard CatalogoHerramientasBrida.herramienta(herramienta)?.firma.contains(accion.accion) == true,
              !accion.huella.isEmpty, accion.huella.count <= 200, accion.huella.allSatisfy(\.isASCII) else {
            throw ErrorDecisionAsistente.rechazada(TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.002"))
        }
        do {
            let datos = try await firmadorAcciones.firmar(
                accion: accion.accion, huella: accion.huella,
                confirmacion: .trasPeticionAlAsistente(accion: accion.accion, huella: accion.huella))
            return String(decoding: try JSONEncoder().encode(datos), as: UTF8.self)
        } catch {
            throw ErrorDecisionAsistente.firmaNoGenerada(TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.005"))
        }
    }

    /// Caducidad que el servidor publicó con la solicitud, en milisegundos desde la época.
    static func expiraFirmable(_ expiraMs: Int64?) -> Int64? {
        guard let expiraMs, expiraMs > 0 else { return nil }
        return expiraMs
    }

    /// Devuelve la decisión registrada por el servidor («aprobada» o «cancelada»).
    func decidir(_ confirmacion: ConfirmacionPendienteAsistente, aprobada: Bool) async throws -> String {
        guard Self.idValido(confirmacion.id) else {
            throw ErrorDecisionAsistente.rechazada(TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.001"))
        }
        // Sin herramienta ni huella no se firma nada: la tarjeta no puede ligar la aprobación a la acción.
        guard let herramienta = Self.herramientaFirmable(confirmacion.herramienta) else {
            throw ErrorDecisionAsistente.rechazada(TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.002"))
        }
        guard let huella = Self.huellaFirmable(confirmacion.huella) else {
            throw ErrorDecisionAsistente.rechazada(TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.003"))
        }
        guard let expiraMs = Self.expiraFirmable(confirmacion.expiraMs) else {
            throw ErrorDecisionAsistente.rechazada(TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.004"))
        }
        let decision: DecisionEd25519.Decision = aprobada ? .aprobada : .cancelada
        let firma: Data
        do {
            firma = try firmante.firmar(confirmacion: confirmacion.id, herramienta: herramienta,
                                        huella: huella, expiraMs: expiraMs, decision: decision)
        } catch {
            throw ErrorDecisionAsistente.firmaNoGenerada(TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.005"))
        }
        var firmas = FirmanteDecisionEd25519.hex(firma)
        if aprobada, let accion = confirmacion.firma {
            firmas += "\n" + (try await firmarAccion(accion, de: herramienta))
        }
        let orden = aprobada ? "aprobar" : "cancelar"
        let argumentos = ["-B", "-m", "brida_mcp", "confirmar", confirmacion.id, orden]
        let python = self.python
        let carpeta = servidor.carpetaPaquete
        let entorno = servidor.entorno
        let entregadas = Data(firmas.utf8)
        return try await Task.detached(priority: .userInitiated) { () throws -> String in
            let proceso = Process()
            let entrada = Pipe()
            entrada.fileHandleForWriting.evitarSIGPIPE()
            let salida = Pipe()
            let error = Pipe()
            proceso.executableURL = URL(fileURLWithPath: python)
            proceso.arguments = argumentos
            proceso.currentDirectoryURL = URL(fileURLWithPath: carpeta, isDirectory: true)
            proceso.environment = entorno
            proceso.standardInput = entrada
            proceso.standardOutput = salida
            proceso.standardError = error
            do { try proceso.run() } catch { throw ErrorDecisionAsistente.servidorNoEjecutado }
            var firmaEntregada = true
            do {
                try entrada.fileHandleForWriting.write(contentsOf: entregadas)
            } catch {
                // El servidor salió sin leer la firma: su salida de error, si la hay, dice por qué.
                firmaEntregada = false
            }
            try? entrada.fileHandleForWriting.close()
            let textoSalida = String(decoding: salida.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let textoError = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            proceso.waitUntilExit()
            guard firmaEntregada, proceso.terminationStatus == 0 else {
                let motivo = textoError.trimmingCharacters(in: .whitespacesAndNewlines)
                throw ErrorDecisionAsistente.rechazada(motivo.isEmpty ? TextosZona02a.t("zona02a.asistenteconfirmadoraccionasiste.006") : motivo)
            }
            return textoSalida.trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}
