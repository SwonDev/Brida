"""Confirmación firmada de las acciones con efecto (tras la revisión de seguridad).

La confirmación de antes (`confirmado: true` + la huella del plan) solo prueba que el llamador vio el plan: la huella
sale en salidas de lectura. Ahora la confirmación puede llevar una FIRMA de la interfaz de Brida:
- Brida tiene una clave ECDSA P-256 en el Secure Enclave, no exportable y con control de acceso a la app firmada con su
  identidad estable. Nunca está en archivos ni en salidas, y el backend no la ve.
- El backend solo guarda la clave PÚBLICA (que no es secreta) y verifica con LibreSSL del sistema. Se eligió una firma
  asimétrica y no HMAC: con HMAC el backend necesitaría la misma clave, y entonces no sería solo de Brida.

Mensaje que se firma (UTF-8, líneas separadas por «\\n», sin salto final):
    brida-confirmacion:v1
    <accion>          p. ej. autopiloto.ejecutar (tabla ACCIONES)
    <huella>          la misma `confirmacion.huella`
    <fecha>           UTC, AAAA-MM-DDThh:mm:ssZ; vale ±10 min
    <nonce>           16-64 caracteres [A-Za-z0-9_-], de un solo uso

`confirmacion.firma = {algoritmo: "ecdsa-p256-sha256", fecha, nonce, valor: base64(firma DER)}`.

La firma es obligatoria siempre, también antes de que Brida registre su clave: una confirmación sin ella da
`error.codigo: "firma"`.

Registro (`firma registrar --json-stdin`): se conserva el historial de claves con etiqueta, huella y estado activa o
revocada. El esquema anterior de clave única se migra al leerse con la etiqueta «Brida instalada». Las claves locales
adicionales solo se dan de alta o revocan con el usuario local y una confirmación firmada por el operador; el alta
acotada de «Brida Pruebas» también puede autorizarla la clave principal desde una acción local de Brida instalada.
Ambas rutas protegen la clave instalada. `firma estado --json` expone metadatos de las claves, nunca sus valores
públicos completos.
"""

import datetime
import subprocess

from . import rutas
from .firmas_nucleo import (
    ACCIONES,
    ACCIONES_OPERADOR,
    ALGORITMO,
    AUDITORIA,
    ESTADO,
    ESTADO_OPERADOR,
    ETIQUETA_BRIDA_PRUEBAS,
    NONCES,
    OPENSSL,
    PREFIJO_CONFIRMACION,
    PREFIJO_CONFIRMACION_DOMINIO,
    PREFIJO_OPERADOR,
    PREFIJO_OPERADOR_REVOCAR,
    PREFIJO_SELLO_REGISTRO,
    RE_NONCE,
    SELLO,
    TRANSACCION_PENDIENTE,
    VERSION_CONTRATO,
    _ahora,
    _anotar_operador,
    _crear_registro,
    _der_clave,
    _entrada_clave,
    _fecha_valida,
    _guardar_json_firmas,
    _huella_clave,
    _verificar_firma,
    estado_operador,
    huella_solicitud_clave,
    mensaje,
    mensaje_dominio,
)
from .firmas_almacen import (
    ErrorAuditoriaFinal,
    RegistroOcupado,
    _anotar_auditoria,
    _bloquear_registro,
    _cerrojo_firmas,
    reconciliar_al_arrancar,
    reconciliar_transaccion_pendiente,
)
from .firmas_ranuras import (
    REGISTRO_RANURA,
    _cargar_registro_ranura,
    _raiz_ranuras_derivada,
    _rutas_datos,
    raiz_ranura,
)
from .firmas_registro import (
    ACCION_ALTA,
    CLAVE_PLIST_ANCLA,
    CODESIGN,
    ErrorAncla,
    VERSION_ANCLA,
    _ancla_brida_propia,
    _brida_propia,
    _canon_ledger,
    _guardar_registro,
    _huella_ledger,
    _iniciar_nonces,
    _leer_nonces,
    _necesita_sello,
    _proveedor_ancla,
    _prueba,
    _registro,
    _registro_vacio,
    huella_registro,
)
from .firmas_verificacion import (
    _comprobar,
    _motivo_operador_sin_aval,
    estado,
    firmante,
    verificacion,
    verificar,
)
from .firmas_autorizacion import (
    _clave_sello,
    alta_autorizacion,
    alta_permiso,
    autorizacion_valida,
    permiso_valido,
    registrar_operador,
    revocar_operador,
    sellar,
    sello_valido,
)
from .firmas_comandos import (
    _guardar_registro_con_auditoria,
    asignar_alcance_clave,
    recuperar_registro,
    registrar,
    registrar_clave_local,
    registrar_pruebas_desde_brida,
    registrar_ranura,
    reparar_nonces,
    revocar_clave_local,
)
