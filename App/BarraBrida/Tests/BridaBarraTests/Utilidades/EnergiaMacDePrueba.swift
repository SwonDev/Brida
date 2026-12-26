import Foundation
import IOKit.pwr_mgt

enum EnergiaMacDePrueba {
    /// Los avisos de energía de Brida que este proceso tiene puestos.
    static func avisosPropios() -> Int {
        var copia: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&copia) == kIOReturnSuccess,
              let todos = copia?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return -1 }
        return (todos[NSNumber(value: getpid())] ?? []).count { $0[kIOPMAssertionNameKey] as? String == "Brida" }
    }
}
