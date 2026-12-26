//
//  PermisoDeCuenta.swift — lo que hay que saber de trabajar con la cuenta propia, y el permiso para que siga solo
//

import GestorModelosCore
import SwiftUI

/// Que el trabajo sale a internet y gasta su plan se lee siempre, sin pasar el ratón ni desplegar nada.
struct AvisoDeCuenta: View {
    let programa: ProgramaTrabajo

    var body: some View {
        Text(TextosTareas.t("cuenta.aviso", programa.nombre)).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("trabajar.cuenta.aviso")
    }
}

/// Vale para todas las tareas de ese programa, y se quita en el mismo sitio.
struct PermisoDeCuenta: View {
    let cuentas: AlmacenCuentas
    let programa: ProgramaTrabajo

    private var puede: Bool { cuentas.puedeSolo(programa) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            InterruptorBrida(TextosTareas.t("cuenta.permiso", programa.nombre),
                             activo: Binding(get: { puede }, set: { nuevo in Task { await cuentas.dejarSolo(programa, nuevo) } }))
                .disabled(cuentas.cambiando)
            Text(TextosTareas.t(puede ? "cuenta.permiso.si" : "cuenta.permiso.no")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let fallo = cuentas.fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Con quién se trabaja: los modelos de este Mac y, detrás, los programas que la persona tiene con su cuenta. Quien no tiene ninguno ve
/// solo sus modelos, como siempre.
@MainActor
enum ConQuien {
    static func acciones(modelos: ModelosTrabajar, cuentas: [ProgramaConCuenta], modelo: String?, programa: ProgramaTrabajo,
                         elegir: @escaping (ProgramaTrabajo, String) -> Void) -> [AccionMenuBrida] {
        modelos.map { otro in
            AccionMenuBrida(titulo: otro.nombre, marcada: !programa.esDeCuenta && otro.id == modelo) { elegir(.omp, otro.id) }
        } + cuentas.filter(\.instalado).enumerated().map { posicion, cuenta in
            AccionMenuBrida(titulo: TextosTareas.t(cuenta.disponible ? "cuenta.con" : "cuenta.sin-sesion", cuenta.programa.nombre),
                            habilitada: cuenta.disponible, marcada: cuenta.programa == programa, abreGrupo: posicion == 0 && !modelos.isEmpty) {
                elegir(cuenta.programa, "")
            }
        }
    }

    /// Cómo se llama quien trabaja.
    static func nombre(_ programa: ProgramaTrabajo, _ modelo: String, _ modelos: ModelosTrabajar) -> String {
        programa.esDeCuenta ? programa.nombre : modelos.nombre(modelo)
    }
}

extension TareaBrida {
    /// El modelo que la hace o, si usa la cuenta de la persona, el programa.
    @MainActor
    func quien(_ modelos: ModelosTrabajar) -> String { ConQuien.nombre(programa, modelo, modelos) }
}
