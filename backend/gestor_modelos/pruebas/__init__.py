"""Las pruebas del backend. Al importarlas se pone un cerrojo: ninguna borra ni mueve nada fuera de los temporales.

`suite-aislada.sh` ya las lanza con su propia casa; esto protege también a quien las lance de otra manera. Un `setUp`
que limpia `rutas.HF_HUB` vaciaría la biblioteca de verdad si las rutas se leyeron antes de aislarse."""
import os
import pwd
import sys
import tempfile

_CASA = os.path.realpath(pwd.getpwuid(os.getuid()).pw_dir)
_DECLARADAS = [os.path.realpath(r) for v in ("BRIDA_TMP", "BRIDA_BUILDS", "GESTOR_PRUEBA", "GESTOR_NVME_PRUEBA",
                                             "GESTOR_PRUEBA_RAIZ", "HOME") if (r := os.environ.get(v))]
# La casa de verdad y lo que la contiene no son temporales, los nombre quien los nombre.
_PROPIAS = tuple({os.path.realpath(r) + os.sep for r in ("/tmp", "/var/tmp", "/var/folders", tempfile.gettempdir(), *_DECLARADAS)
                  if not (_CASA + os.sep).startswith(os.path.realpath(r).rstrip(os.sep) + os.sep)})
_ACTOS = {"os.remove": 1, "os.rmdir": 1, "shutil.rmtree": 1, "os.rename": 2, "shutil.move": 2}


def _fuera(ruta) -> bool:
    if not isinstance(ruta, (str, bytes, os.PathLike)):
        return False
    ruta = os.path.abspath(os.fsdecode(ruta))
    real = os.path.join(os.path.realpath(os.path.dirname(ruta)), os.path.basename(ruta))
    return not real.startswith(_PROPIAS) and "__pycache__" not in real


def _cerrojo(acto: str, datos: tuple) -> None:
    rutas = _ACTOS.get(acto)
    # Con una carpeta abierta (`dir_fd`) la ruta es relativa a ella: ya respondió por ella quien la recorre.
    if rutas is None or any(isinstance(d, int) and d >= 0 for d in datos[rutas:]):
        return
    for ruta in datos[:rutas]:
        if _fuera(ruta):
            raise RuntimeError(f"una prueba iba a borrar o mover algo que no es suyo: {os.fsdecode(ruta)}")


sys.addaudithook(_cerrojo)
