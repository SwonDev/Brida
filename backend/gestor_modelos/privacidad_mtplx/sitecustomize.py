"""Privacidad de MTPLX (gestor v2): MTPLX escribe en su salida, por cada respuesta, una línea
`mtplx_openai_generation` con `text_preview` (los primeros 120 caracteres de la respuesta), y esa salida acaba en
el registro del servicio o del gestor. MTPLX no trae ningún interruptor para quitarlo, así que este `sitecustomize`
(lo carga Python al arrancar porque mcode-servidor pone esta carpeta en PYTHONPATH, solo para el motor mtplx)
envuelve sys.stdout y sys.stderr y cambia el valor por «[redactado]».

La línea se sigue escribiendo a propósito: la descarga por inactividad usa la fecha del registro como señal de uso.
No depende de la versión de MTPLX (no toca su código, solo lo que escribe), pero sí del nombre de la clave: lo
comprueban las pruebas del gestor (test_privacidad) y la búsqueda de un canario tras cada actualización."""
import re
import sys

_PATRON = re.compile(r'("(?:text_preview|prompt_preview)"\s*:\s*)"(?:[^"\\\n]|\\.)*"')
_ABIERTO = re.compile(r'("(?:text_preview|prompt_preview)"\s*:\s*)"(?:[^"\\\n]|\\.)*\\?$')


def _redactar(s):
    if "_preview" not in s:
        return s
    return _ABIERTO.sub(r'\1"[redactado]"', _PATRON.sub(r'\1"[redactado]"', s))


class _Redactor:
    """Envuelve un flujo de texto: redacta en write() y delega todo lo demás."""

    def __init__(self, base):
        self._base = base

    def write(self, s):
        if isinstance(s, str):
            try:
                t = _redactar(s)
            except Exception:
                t = "[línea redactada]\n" if "_preview" in s else s
        else:
            t = s
        self._base.write(t)
        return len(s)

    def writelines(self, lineas):
        for l in lineas:
            self.write(l)

    def __getattr__(self, nombre):
        return getattr(self._base, nombre)


for _nombre in ("stdout", "stderr"):
    _flujo = getattr(sys, _nombre, None)
    if _flujo is not None and not isinstance(_flujo, _Redactor):
        setattr(sys, _nombre, _Redactor(_flujo))
