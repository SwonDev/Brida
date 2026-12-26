//
//  AlmacenTareas+Acciones.swift — lo que la persona pide de una tarea, y cómo se le cuenta lo que ha pasado
//
//  Un fallo se queda junto a la tarea que lo ha dado, con sus palabras. Mientras se contesta a una, no se le puede pedir otra cosa.
//

import Foundation
import GestorModelosCore

extension AlmacenTareas {
    /// Las que están repartidas por lo que toca hacer.
    var grupos: GruposTareas { GruposTareas(tareas) }

    /// Pide algo que no necesita más datos. `true` si ha salido.
    @discardableResult
    func hacer(_ gesto: OrdenTareas.Gesto, con tarea: TareaBrida) async -> Bool { await hacer(.gesto(gesto, tarea.id), con: tarea) }

    @discardableResult
    func hacer(_ orden: OrdenTareas, con tarea: TareaBrida) async -> Bool {
        var salio = false
        await fichas.haciendo(tarea.id) {
            do {
                try await pedir(orden)
                fichas.remates[tarea.id] = nil
                salio = true
            } catch {
                fichas.remates[tarea.id] = .fallo(ErrorLegible.causa(error))
            }
        }
        return salio
    }

    /// Une sus cambios con la carpeta de este momento, si siguen siendo los de `foto`.
    func llevar(_ tarea: TareaBrida, foto: String) async {
        await fichas.haciendo(tarea.id) {
            do {
                let hecho = try await pedir(.llevar(tarea.id, foto: foto))
                fichas.remates[tarea.id] = Self.remate(hecho)
            } catch {
                fichas.remates[tarea.id] = .fallo(ErrorLegible.causa(error))
            }
        }
        await haCambiadoLaCarpeta(tarea)
    }

    /// Lo que se tiene delante decía qué pasaría al llevarla, y las demás que están listas pueden haber dejado de encajar. Son segundos,
    /// y ya no es cosa de ella: mientras, se le puede pedir otra cosa.
    private func haCambiadoLaCarpeta(_ tarea: TareaBrida) async {
        await fichas.releer(tarea.id)
        await fichas.comprobar([tarea.carpeta])
    }

    func deshacer(_ tarea: TareaBrida) async {
        await fichas.haciendo(tarea.id) {
            do {
                let hecho = try await pedir(.gesto(.deshacer, tarea.id))
                fichas.remates[tarea.id] = switch hecho.resultado {
                case "deshecha": .deshecha(seQuedan: hecho.seQuedan)
                case "choca": .noSeDeshace(hecho.archivos.map(\.ruta))
                default: Self.remate(hecho)
                }
            } catch {
                fichas.remates[tarea.id] = .fallo(ErrorLegible.causa(error))
            }
        }
        await haCambiadoLaCarpeta(tarea)
    }

    private static func remate(_ hecho: HechoTarea) -> FichasTareas.Remate? {
        switch hecho.resultado {
        case "llevada": .llevada(saltados: hecho.saltados, motivo: hecho.motivo)
        case "nada": .nada
        case "choca": .choca(hecho.archivos.map(\.ruta))
        case "rechazada": .rechazada(hecho.archivos)
        case "cambiada": .cambiada
        case "sin_unir": .sinUnir(hecho.archivos.map(\.ruta))
        default: nil
        }
    }

    /// Lo que se perdería al descartarla. Vacío si no se pierde nada y solo falta confirmarlo: su programa está abierto. Nil si ya se
    /// ha descartado o no se ha podido.
    func descartar(_ tarea: TareaBrida, confirmado: Bool) async -> [String]? {
        var pierde: [String]?
        await fichas.haciendo(tarea.id) {
            do {
                let hecho = try await pedir(.descartar(tarea.id, confirmado: confirmado))
                if hecho.resultado == "pregunta" { pierde = hecho.sePerderia }
                fichas.remates[tarea.id] = nil
            } catch {
                fichas.remates[tarea.id] = .fallo(ErrorLegible.causa(error))
            }
        }
        return pierde
    }

    /// Manda los comentarios que aún no se han pedido y, si lo hay, un texto. `true` si se han mandado.
    func pedirArreglos(_ tarea: TareaBrida, texto: String = "", de revision: AlmacenRevision) async -> Bool {
        let nuevos = revision.registro.porPedir
        guard await hacer(.arreglos(tarea.id, texto: texto, comentarios: nuevos.map { ComentarioArreglo($0, revision.situaciones[$0.id]) }),
                          con: tarea) else { return false }
        revision.registro.marcarPedidos(nuevos.map(\.id))
        return true
    }

    /// Cómo se comprueba lo que se haga en una carpeta. Nil si no se ha podido leer.
    func comprobacion(en carpeta: String) async -> ComprobacionCarpeta? {
        do { return try await cliente.comprobacion(.verProyecto(carpeta: carpeta)) } catch { return nil }
    }

    /// Con `pruebas` vacío vuelve a usarse la orden del proyecto. Devuelve por qué no se ha podido, si no se ha podido.
    func poner(pruebas: String, en antes: ComprobacionCarpeta) async -> String? {
        let limpia = pruebas.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await cliente.comprobacion(.ponerProyecto(carpeta: antes.carpeta, pruebas: limpia.isEmpty ? nil : limpia, conRepaso: antes.conRepaso))
            return nil
        } catch {
            return ErrorLegible.causa(error)
        }
    }

    /// Que las que se quedarían paradas empiecen desde la copia de la anterior.
    func seguirSolas(_ cadenas: [CadenaParada]) async {
        for cadena in cadenas where cadena.puedeSeguirSola {
            await hacer(.tras(cadena.segunda.id, cadena.segunda.tras, sola: true), con: cadena.segunda)
        }
    }

    /// Una detrás de la que tiene encima, o delante de la que tiene debajo, de las que se ven. `carpeta`: si solo se ven las de una.
    func mover(_ tarea: TareaBrida, _ paso: Int, en carpeta: String? = nil) async {
        let cola = grupos.enCola, visibles = cola.filter { carpeta == nil || $0.carpeta == carpeta }.map(\.id)
        guard let posicion = visibles.firstIndex(of: tarea.id), visibles.indices.contains(posicion + paso) else { return }
        let vecina = visibles[posicion + paso], ids = cola.map(\.id)
        let destino = paso < 0 ? vecina : ids.firstIndex(of: vecina).flatMap { $0 + 1 < ids.count ? ids[$0 + 1] : nil }
        await fichas.haciendo(tarea.id) {
            do {
                try await mover(tarea.id, antes: destino)
            } catch {
                fichas.remates[tarea.id] = .fallo(ErrorLegible.causa(error))
            }
        }
    }
}

private extension ComentarioArreglo {
    /// Con las líneas de ahora: el archivo ha podido cambiar desde que se escribió.
    init(_ comentario: ComentarioRevision, _ situacion: SituacionComentario?) {
        let ahora: (Int, Int)? = switch situacion {
        case .lineas(let desde, let hasta): (desde, hasta)
        case .cambiada(let cerca), .sinCambios(let cerca): (cerca, cerca)
        default: comentario.ancla.map { ($0.desde, $0.hasta) }
        }
        // De una línea que ya no está, su número es el de antes: lo que la señala es lo que decía.
        let quitada = comentario.ancla?.lado == .antes
        self.init(id: comentario.id, archivo: comentario.archivo, linea: quitada ? nil : ahora?.0, hasta: quitada ? nil : ahora.flatMap { $0.1 > $0.0 ? $0.1 : nil },
                  cita: comentario.ancla.map { $0.citado.joined(separator: "\n") }, texto: comentario.texto)
    }
}
