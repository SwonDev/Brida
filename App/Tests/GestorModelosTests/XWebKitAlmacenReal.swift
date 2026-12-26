//
//  XWebKitAlmacenReal.swift — padre serializado de las pruebas WebKit de X
//
//  Las pruebas WebKit de X se anidan bajo un padre `.serialized`. Por defecto usan
//  `WKWebsiteDataStore.nonPersistent()` sin escribir en `~/Library/WebKit`; solo la prueba
//  opt-in de dos procesos usa almacenes persistentes cuando se activa `BRIDA_PRUEBAS_WEBKIT_REAL=1`.
//

import Testing

@Suite("X · pruebas WebKit aisladas", .serialized, .estadoDePruebaPropio)
enum XWebKitAlmacenReal {}
