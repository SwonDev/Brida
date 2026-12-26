"""Arnés determinista del cierre atendido dentro de un callback weakref.

Reproduce el gestor que no se cierra: la señal de parada se atiende DENTRO de un callback de weakref del hilo principal. Con
sys.exit el SystemExit se descarta («Exception ignored») y el proceso sobrevive; con
os._exit sale con el código operativo. El handler es el genuino
(instalar_senales_parada) del mcode-servidor bajo prueba.

Uso: python3.12 -B _arnes_cierre.py <raiz_backend> <modo> <carpeta temporal de quien llama>
  term:           SIGTERM sin parada pedida -> 128+15 = 143
  parar:          marca PARADA + SIGTERM     -> 0
  int:            SIGINT sin parada pedida   -> 128+2 = 130
"""
import gc, importlib.machinery, importlib.util, os, signal, sys, time, weakref

backend = os.path.abspath(sys.argv[1])
modo, raiz = sys.argv[2], os.path.abspath(sys.argv[3])

home = os.path.join(raiz, "home"); os.makedirs(home, exist_ok=True)
bt = os.path.join(raiz, "brida-tmp"); os.makedirs(os.path.join(bt, "pruebas-gestor", "caso"), exist_ok=True)
for var in ("GESTOR_PRUEBA", "GESTOR_TEST_INTERNO", "GESTOR_TMP_PRUEBAS", "GESTOR_PRUEBA_RAIZ"):
    os.environ.pop(var, None)
os.environ["HOME"] = home
os.environ["BRIDA_TMP"] = bt
os.environ["GESTOR_PRUEBA"] = os.path.join(bt, "pruebas-gestor", "caso")
os.environ["MODELOS_INSTANCIA"] = "mcode"
sys.path.insert(0, backend)
sys.argv = ["mcode-servidor", "--instancia", "mcode"]

cargador = importlib.machinery.SourceFileLoader("mcode_servidor", os.path.join(backend, "bin", "mcode-servidor"))
modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader("mcode_servidor", cargador))
cargador.exec_module(modulo)


class _Srv:  # sustituto mínimo: apagar solo usa srv.server_close()
    def server_close(self):
        pass


modulo.instalar_senales_parada(_Srv())
if modo == "parar":
    open(modulo.PARADA, "w").write("marca de parada pedida")


senal = signal.SIGINT if modo == "int" else signal.SIGTERM


def cb(_ref):
    os.kill(os.getpid(), senal)


x = type("_X", (), {})()
w = weakref.ref(x, cb)
del x
gc.collect()

# Si llegamos aquí, el SystemExit de la señal se descartó dentro del callback.
sys.stderr.write("SIGUIENTE: el proceso sobrevivió a la señal\n")
sys.stderr.flush()
while True:  # el servidor que sigue vivo; quien llama corta por timeout
    time.sleep(1)
