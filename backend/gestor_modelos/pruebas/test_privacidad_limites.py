"""Límites de palabra del saneador: un dato pegado no sale y las palabras no se censuran.

Datos sintéticos. Cada fuga se comprueba por la vía que sale del equipo (`saneador_divulgacion.saneador`) o por las
dos funciones públicas de `privacidad`; cada frase corriente debe quedar intacta y no disparar la detección, porque
`saneador_divulgacion` omite entero el texto que la dispara."""
# portabilidad: fixture sintético
# Motivo: los tokens de este módulo prueban límites y redacción; no son credenciales.
from __future__ import annotations

import os
import random
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import privacidad, saneador_divulgacion  # noqa: E402

VALOR = "Zq7Wk2Xv9Jp4"                      # valor de una credencial
CUERPO = "Zq7Wk2Xv9Jp4Nm6Rt8Ys3Bd5Fg1Hc0La"  # cuerpo largo de un token, sin separadores

# Delante: signos, `_` (que `\b` trata como letra), letras y palabras. Detrás: signos y `_`.
DELANTE = ("", " ", "_", "(", "=", ":", "-", ".", "a_", "x", "clave")
DETRAS = ("", " fin", ".", ",", ")", "_")


def _enviado(texto: str) -> str:
    """Lo que saldría hacia el proveedor remoto para un resumen con este texto (vacío si se omite)."""
    with mock.patch.object(saneador_divulgacion, "_identificadores_maquina", return_value=()):
        return saneador_divulgacion.saneador({"resumen": texto})["datos"].get("resumen", "")


class _Fugas(unittest.TestCase):
    def sin_rastro(self, entrada: str, *residuos: str) -> None:
        limpio = privacidad.sanear_texto(entrada)
        for residuo in residuos:
            self.assertNotIn(residuo, limpio, f"{entrada!r} -> {limpio!r}")
        self.assertTrue(privacidad.detectar_datos_privados(entrada), repr(entrada))

    def matriz(self, dato: str, residuo: str, delante=DELANTE, detras=DETRAS) -> None:
        for antes in delante:
            for despues in detras:
                with self.subTest(antes=antes, despues=despues, dato=dato[:12]):
                    self.sin_rastro(antes + dato + despues, residuo)


class TestFugasDelHallazgo(_Fugas):
    """Las tres fugas reales, comprobadas en la salida del envío remoto."""

    def test_las_tres_fugas_no_llegan_al_envio_remoto(self):
        for entrada, residuo in (("no responde mac-casa.local_", "mac-casa"),
                                 ("no responde a_mac-casa.local_b", "mac-casa"),
                                 (f"la configuración dice xpassword:{VALOR}", VALOR)):
            with self.subTest(entrada=entrada):
                self.sin_rastro(entrada, residuo)
                self.assertNotIn(residuo, _enviado(entrada))

    def test_un_numero_enorme_no_deja_el_texto_sin_limpiar(self):
        self.sin_rastro(f"&#{'1' * 5000}; no responde mac-casa.local_", "mac-casa")
        self.sin_rastro(f"ana&#{'0' * 5000}64;casa.example.com", "ana")

    def test_la_censura_de_mas_del_hallazgo(self):
        for frase in ("el skill de voz no responde", "modelo skywork sin pesos"):
            self.assertEqual(_enviado(frase), frase)


class TestPegados(_Fugas):
    def test_tokens_con_prefijo(self):
        for prefijo in ("hf_", "sk-", "sk_", "sk-proj-", "sk-ant-api03-", "ghp_", "gho_", "github_pat_"):
            self.matriz(prefijo + CUERPO, CUERPO)
        self.matriz("xoxb-1234567890-" + CUERPO, CUERPO)
        self.matriz("hf-" + CUERPO, CUERPO)   # `hf-` solo con forma de clave: `hf-instruct-7b` es un modelo

    def test_clave_de_acceso_de_aws(self):
        self.matriz("AKIA" + "IOSFODNN7EXAMPLE", "IOSFODNN7EXAMPLE")
        self.matriz("ASIA" + "IOSFODNN7EXAMPLE", "IOSFODNN7EXAMPLE")

    def test_clave_de_google(self):
        self.matriz("AIza" + CUERPO, CUERPO)

    def test_jwt_sin_dejar_la_cabecera(self):
        jwt = "eyJhbGciOiJIUzI1NiJ9.c3ViamVjdG8xMjM.firmaSintetica01"
        self.matriz(jwt, "eyJhbGci")
        self.matriz(jwt, "c3ViamVjdG8")

    def test_bearer(self):
        for separador in (" ", ": ", "=", "_"):
            self.matriz(f"Bearer{separador}{VALOR}", VALOR)

    def test_asignaciones_pegadas_y_separadas(self):
        for clave in ("password", "token", "passwd", "secret", "api_key", "access_key", "private_key", "auth",
                      "session", "apiKey"):
            for separador in (":", "=", ": ", " = ", "_: "):
                with self.subTest(clave=clave, separador=separador):
                    self.matriz(f"{clave}{separador}{VALOR}", VALOR, delante=("", "x", "mi", "_", "db_", "("))
        for entrada in (f"mipassword={VALOR}", f"miToken: {VALOR}", f"xapi_key={VALOR}"):
            self.sin_rastro(entrada, VALOR)

    def test_cabeceras_y_variables(self):
        for antes in ("", "_", "x"):
            self.sin_rastro(f"{antes}Authorization: Token {VALOR}", VALOR)
            self.sin_rastro(f"{antes}Cookie: sid={VALOR}", VALOR)
            self.sin_rastro(f"{antes}Set-Cookie: sid={VALOR}", VALOR)
        self.sin_rastro(f"_MI_VARIABLE={VALOR}", VALOR)
        self.sin_rastro("_Basic YWJjZGVm", "YWJjZGVm")   # no lo reconoce el detector de base64

    def test_url(self):
        for antes in DELANTE:   # la firma de la consulta solo la tapa el patrón de URL, no el de rutas
            self.sin_rastro(f"{antes}https://example.test/descarga?sig={VALOR}", "example.test", "descarga", VALOR)

    def test_rutas_de_usuario(self):
        for ruta, residuo in (("/Users/anasintetica/datos", "anasintetica"),
                              ("/Volumes/DiscoSintetico/modelos", "DiscoSintetico"),
                              ("/private/var/folders/zz/sintetico", "folders"),
                              ("~/CarpetaSintetica/pesos", "CarpetaSintetica")):
            self.matriz(ruta, residuo)
        for antes in ("", "_", "(", "="):
            self.sin_rastro(f"{antes}~anasintetica/datos", "anasintetica")
            self.sin_rastro(f"{antes}Users/anasintetica/datos", "anasintetica")
            self.sin_rastro(f"{antes}C:\\Users\\anasintetica", "anasintetica")

    def test_direcciones(self):
        self.matriz("192.168.77.10", "168.77",
                    delante=("", " ", "_", "(", "=", ":", "-", ".", "ip_", "ip", "host", "srv", "v"))
        self.matriz("0xC0A84D0A", "C0A84D0A", delante=("", "_", "(", "="), detras=("", " fin", ".", "_"))
        no_hex = ("", " ", "_", "(", "=", "x", "mac_")
        self.matriz("aa:bb:cc:dd:ee:ff", "aa:", delante=no_hex)
        self.matriz("aa-bb-cc-dd-ee-ff", "bb-cc-dd", delante=no_hex)
        self.matriz("fe80::1c2d", "1c2d", delante=("", "_", "(", "=", "ip", "x"))
        self.matriz("2001:db8:85a3:8d3:1319:8a2e:370:7348", "2001", delante=("", "_", "(", "="))

    def test_hosts_con_guion_bajo_o_signos(self):
        for host in ("mac-casa.local", "equipo.lan", "equipo.corp", "10.in-addr.arpa", "mac-casa.empresa.local"):
            self.matriz(host, host.split(".")[0], delante=("", " ", "_", "(", "=", ":", "a_", "x"))
            self.sin_rastro(f"a_{host}_b", host.split(".")[0])
        for host in ("nas.internal", "nas.home", "servidor.empresa.example"):
            self.sin_rastro(f"{host}_", host)

    def test_correo(self):
        self.matriz("ana.sintetica@example.test", "sintetica", delante=("", "_", "(", "=", ":", "x"))


class TestNoSeCensura(unittest.TestCase):
    """Frases y nombres corrientes: salen idénticos y no disparan la detección."""

    FRASES = (
        "el skill de voz no responde",
        "modelo skywork sin pesos",
        "el hflens falla ahora mismo",
        "Hola, skill de voz instalado",
        "usa un modelo hf-instruct-7b cuantizado",
        "carga hf:org/nombre desde el catálogo",
        "abre task-manager-config y disk-utility",
        "el risk-assessment del kiosk-mode sigue pendiente",
        "la task-list de hoy está completada",
        "la sonda. Revisa el registro. Fin.",
        "El motor no arranca. Comprueba el volumen. Reinicia Brida.",
        "¿Responde el servidor? No. Revisa la red. ¡Hecho!",
        "mueve el archivo y/o la carpeta a 20 km/h",
        "la entrada/salida de audio, los altavoces/etc.",
        "la contraseña no se guarda y el token caducó ayer",
        "no tienes permiso de sesión",
        "max_tokens=4096 y tokens: 512",
        "versión v1.2.3.4 instalada",
        "std::vector falla al reservar",
        "usa error.localizedDescription al informar",
        "el ajuste user.locale es es_ES",
        "ejecuta gestor_modelos.pruebas.test_privacidad",
        "los módulos pruebas.test_ y gestor_modelos.pruebas.test_ se omiten",
        "la variable local_files_only está activa",
        "ejecuta convert_hf_to_gguf.py desde el entorno",
        "faltan peticiones_hf_estimadas en el informe",
        "_BYTES_GIB = 2**30 en la traza",
        "el visor 3D:\\(titulo) no se actualiza",
    )

    def test_sale_intacto_y_no_dispara_la_deteccion(self):
        for frase in self.FRASES:
            with self.subTest(frase=frase):
                self.assertEqual(privacidad.sanear_texto(frase), frase)
                self.assertFalse(privacidad.detectar_datos_privados(frase), frase)
                self.assertEqual(_enviado(frase), frase)

    def test_un_dato_partido_se_sigue_detectando(self):
        """La pasada sin espacios respeta los límites de frase, pero sigue recomponiendo lo partido."""
        for partido in ("mac-studio\n.local", "servidor.empresa.\ncom", "servidor.empresa\n.com",
                        "s\nk-abc123XYZ789", "192.168.\n1.44"):
            with self.subTest(partido=partido):
                self.assertTrue(privacidad.detectar_datos_privados(partido))

    def test_lo_ya_redactado_se_puede_enviar_y_no_se_come_otra_palabra(self):
        limpio = privacidad.sanear_texto(f"cabecera Bearer {VALOR} rechazada por el motor")
        self.assertEqual(limpio, "cabecera Bearer *** rechazada por el motor")
        self.assertEqual(privacidad.sanear_texto(limpio), limpio)
        self.assertFalse(privacidad.detectar_datos_privados(limpio))
        self.assertEqual(_enviado(limpio), limpio)
        self.assertNotIn(VALOR, privacidad.sanear_texto(f"Bearer ***{VALOR}"))   # pegada al valor, no lo protege


class TestUrlNormal(_Fugas):
    """Una URL normal no es un secreto; con credenciales, host privado o datos personales dentro, sí."""

    NORMALES = (
        "https://huggingface.co/org/modelo",
        "https://huggingface.co/Qwen/Qwen4-35B/resolve/main/modelo.safetensors?download=true",
        "https://cdn-lfs.huggingface.co:443/repos/ab/cd",
        "descarga desde https://github.com/ggml-org/llama.cpp/releases, luego reinicia Brida",
        "documentado (https://es.wikipedia.org/wiki/España?uselang=es#Historia).",
        "falló https://pypi.org/simple/hf-transfer/",
        "https://github.com/QwenLM/qwen-code/blob/main/docs/users/configuration/model-providers.md",
    )

    def test_sale_intacta_y_se_puede_enviar(self):
        for texto in self.NORMALES:
            with self.subTest(texto=texto):
                self.assertEqual(privacidad.sanear_texto(texto), texto)
                self.assertFalse(privacidad.detectar_datos_privados(texto))
                self.assertEqual(_enviado(texto), texto)

    def test_loopback_sin_credenciales_se_admite_y_sanea(self):
        urls = (
            "http://127.0.0.1:8790/v1",
            "http://localhost:8080/v1",
            "http://[::1]:8790/v1",
        )
        for url in urls:
            with self.subTest(url=url):
                self.assertFalse(privacidad.detectar_datos_privados(url), url)
                self.assertEqual(privacidad.sanear_texto(url), url)
                self.assertEqual(_enviado(url), url)

    def test_url_loopback_con_credenciales_o_parametros_sensibles_se_rechaza(self):
        urls = (
            "http://usuario:clave-falsa@127.0.0.1:8790/v1",
            "http://token-falso@localhost:8080/v1",
            "http://usuario:clave-falsa@[::1]:8790/v1",
            "http://127.0.0.1:8790/v1?sig=firma-falsa",
            "http://127.0.0.1:8790/v1?token=valor-falso",
            "http://localhost:8080/v1?api_key=valor-falso",
        )
        for url in urls:
            with self.subTest(url=url):
                self.sin_rastro(url, "127.0.0.1", "localhost", "::1", "usuario", "clave-falsa",
                                "token-falso", "firma-falsa", "valor-falso")

    def test_con_credenciales_se_borra_entera(self):
        for url in (f"https://usuario:{VALOR}@huggingface.co/x", f"https://{VALOR}@huggingface.co/x",
                    f"https://ana.perez:{VALOR}@huggingface.co/x", f"https://clave.larga@huggingface.co/{VALOR}"):
            self.sin_rastro(url, VALOR, "huggingface")
        for parametro in ("token", "access_token", "key", "api_key", "apikey", "secret", "client_secret",
                          "X-Amz-Signature", "sig", "code", "password", "pass", "passphrase", "cred", "ticket", "otp",
                          "to%6Ben"):
            for inicio in ("?", "?download=true&", "#"):
                with self.subTest(parametro=parametro, inicio=inicio):
                    self.sin_rastro(f"https://huggingface.co/x{inicio}{parametro}={VALOR}", VALOR, "huggingface")

    def test_clave_y_variantes_espanolas_son_sensibles_en_urls(self):
        sensibles = ("clave", "clave_api", "clave-secreta", "contraseña", "contrasena", "contrase%C3%B1a")
        for base in ("https://api.ejemplo.com/v1", "http://127.0.0.1:8790/v1"):
            for parametro in sensibles:
                url = f"{base}?{parametro}=abc123"
                with self.subTest(url=url):
                    self.sin_rastro(url, "abc123")

        normales = ("https://api.ejemplo.com/v1?download=true", "http://127.0.0.1:8790/v1?download=true")
        for url in normales:
            with self.subTest(url=url):
                self.assertEqual(privacidad.sanear_texto(url), url)
                self.assertFalse(privacidad.detectar_datos_privados(url), url)
                self.assertEqual(_enviado(url), url)

    def test_credencial_en_la_ruta(self):
        opaco = "Zq7Wk2Xv9Jp4Lm8Rt3Ys6Bn1"
        for url in (f"https://hooks.slack.com/services/T0AB12CD3/B0EF45GH6/{VALOR}",
                    f"https://discord.com/api/webhooks/123456789012/{VALOR}",
                    f"https://api.telegram.org/bot123456789:{VALOR}/getMe"):
            self.sin_rastro(url, VALOR)
        self.sin_rastro(f"https://drive.google.com/file/d/{opaco}/view", opaco)
        revision = "https://huggingface.co/org/modelo/commit/0f3a9c1d2b4e5f60718293a4b5c6d7e8f9012345"
        self.assertEqual(privacidad.sanear_texto(revision), revision)

    def test_host_privado_o_dato_personal_dentro_no_es_normal(self):
        for url, residuo in (("http://10.0.0.1:8790/x", "10.0.0.1"), ("http://mac-casa.local:8790/x", "mac-casa"),
                             ("https://nas.casa.lan/x", "nas"), ("http://nas/zqsintetico", "zqsintetico"),
                             ("file:///Users/zqsintetico/x", "zqsintetico"),
                             ("ssh://huggingface.co/zqsintetico", "zqsintetico"),
                             ("https://ejemplo.com/Users/zqsintetico/x", "zqsintetico"),
                             ("https://ejemplo.com/%2FUsers%2Fzqsintetico", "zqsintetico"),
                             ("https://ejemplo.com/a?correo=zq@correo.example", "zq@"),
                             ("https://ejemplo.com/a?ip=192.168.1.44", "192.168"),
                             ("https://ejemplo.com/x,/Users/zqsintetico", "zqsintetico"),
                             ("https://ejemplo.com/x,https://u:zqsintetico@ejemplo.com", "zqsintetico")):
            self.sin_rastro(url, residuo)

    def test_url_con_el_parametro_partido_por_un_salto(self):
        self.assertTrue(privacidad.detectar_datos_privados(f"https://huggingface.co/x?to\nken={VALOR}"))
        self.assertNotIn(VALOR, _enviado(f"https://huggingface.co/x?to\nken={VALOR}"))

    def test_un_token_en_la_ruta_de_una_url_normal_tambien_se_borra(self):
        self.sin_rastro(f"https://huggingface.co/hf_{CUERPO}/x", CUERPO)


class TestTokenDeHuggingFace(_Fugas):
    def test_los_nombres_de_paquetes_y_funciones_no_son_tokens(self):
        for texto in ("activa hf_transfer para descargar", "hf_transfer correctamente configurado",
                      "usa hf_hub_download y hf_xet", "hf_to_gguf no arranca", "instala el paquete hf_transfer.",
                      "hf_transfer HuggingFace 0.1.9", "hf_transfer CORRECTAMENTE instalado"):
            with self.subTest(texto=texto):
                self.assertEqual(privacidad.sanear_texto(texto), texto)
                self.assertFalse(privacidad.detectar_datos_privados(texto))

    def test_el_formato_real_sigue_saliendo(self):
        for token in ("hf_" + "QxRtYpLmNbVcZaSdFgHjKlPoIuYtReWqAz", "hf_abcdefghijklmnop", "hf_corto123",
                      "hf_ab\ncdefghijklmnop", "hf_qwert\nYuIoPaSdFgHjKlZxCvBn",
                      "hf_sintetico\nNoReal1234567890"):
            self.sin_rastro(f"el token {token} fue rechazado", token[-8:])


class TestClavesEnEspanol(_Fugas):
    def test_credential_credencial_y_contrasena(self):
        for clave in ("credential", "credentials", "credencial", "credenciales", "contraseña", "contraseñas",
                      "contrasena", "CONTRASEÑA", "micontraseña", "db_credencial"):
            for entrada in (f"{clave}={VALOR}", f'{{"{clave}": "{VALOR}"}}', f"{clave}: {VALOR}"):
                self.sin_rastro(entrada, VALOR)
        self.sin_rastro(f'{{"contrase\\u00f1a": "{VALOR}"}}', VALOR)   # `json.dumps` por omisión


def _al_guardar(clave, valor="x"):
    """La comprobación de quien persiste (contrato de aprovisionamiento): ¿esta clave de un objeto es una credencial?"""
    if valor is None:
        literal = "null"
    elif valor is True:
        literal = "true"
    elif valor is False:
        literal = "false"
    elif isinstance(valor, int):
        literal = "1" if 0 <= valor < 10**9 else ('"x"' if valor >= 10**9 else str(valor))
    else:
        literal = f'"{valor}"'
    texto = f"{clave}: {literal}"
    return privacidad.redactar_datos_privados(texto) != privacidad.redactar_personal(texto)


class TestClavesDeCredencial(_Fugas):
    SENSIBLES = ("secreto", "secretos", "mi_secreto", "secreto_api", "clave_api", "clave-api", "claveApi",
                 "clave_secreta", "clave-secreta", "claveSecreta", "passphrase", "ssh_passphrase", "pwd", "db_pwd",
                 "credentialId", "credencialUsuario", "passwordNuevo")
    BANDERAS = ("usa_credencial", "usaCredencial", "has_token", "credenciales_configuradas", "credencialesConfiguradas",
                "num_credenciales", "credential_count", "total_credentials", "tiene_contraseña", "requires_password",
                "password_configured", "tiene_secreto")
    LEGITIMAS = ("pin", "pines", "pass_rate", "clave", "clave_modelo", "claves_libres", "secretaria")

    def test_se_rechaza_al_guardar(self):
        for clave in self.SENSIBLES:
            with self.subTest(clave=clave):
                self.assertTrue(_al_guardar(clave))

    def test_se_redacta_en_el_journal(self):
        for clave in self.SENSIBLES:
            for motivo in (f"{clave}={VALOR}", f"{clave}: {VALOR}", f'{{"{clave}": "{VALOR}"}}'):
                with self.subTest(motivo=motivo):
                    self.assertNotIn(VALOR, privacidad.redactar_secretos(motivo))
                    self.assertNotIn(VALOR, _enviado(motivo))

    def test_banderas_y_recuentos_no_son_secretos(self):
        for clave in self.BANDERAS:
            self.assertFalse(_al_guardar(clave, True), clave)
            self.assertFalse(_al_guardar(clave, 12), clave)
            for texto in (f"{clave}: true", f'{{"{clave}": false}}', f"{clave}=0", f"{clave}: 12, y sigue la frase",
                          f"{clave}: true y sigue la frase"):
                with self.subTest(texto=texto):
                    self.assertEqual(privacidad.redactar_secretos(texto), texto)
                    self.assertFalse(privacidad.detectar_datos_privados(texto))

    def test_corte_de_recuento_es_de_nueve_cifras(self):
        for clave in self.BANDERAS:
            with self.subTest(clave=clave):
                self.assertFalse(_al_guardar(clave, 999_999_999), clave)
                self.assertTrue(_al_guardar(clave, 1_000_000_000), clave)
                self.assertTrue(_al_guardar(clave, 10**12), clave)
                self.assertIsNotNone(privacidad._RE_VALOR_TRIVIAL.fullmatch("999999999"))
                self.assertIsNone(privacidad._RE_VALOR_TRIVIAL.fullmatch("1000000000"))
                texto_nueve = f"{clave}: 999999999"
                texto_diez = f"{clave}: 1000000000"
                self.assertEqual(privacidad.redactar_secretos(texto_nueve), texto_nueve)
                self.assertNotIn("1000000000", privacidad.redactar_secretos(texto_diez))
                self.assertTrue(privacidad.detectar_datos_privados(texto_diez))

    def test_null_es_trivial_en_privacidad(self):
        for texto in ("usa_credencial: null", '{"has_token": null}'):
            with self.subTest(texto=texto):
                self.assertEqual(privacidad.redactar_secretos(texto), texto)
                self.assertFalse(privacidad.detectar_datos_privados(texto))
        self.assertFalse(_al_guardar("usa_credencial", None))

    def test_host_loopback_suelto_sigue_siendo_dato_personal(self):
        texto = "127.0.0.1:8790"
        self.assertTrue(privacidad.detectar_datos_privados(texto))
        self.assertEqual(privacidad.sanear_texto(texto), "<host>:8790")

    def test_una_bandera_con_un_valor_de_verdad_se_redacta(self):
        for clave in self.BANDERAS:
            for texto in (f"{clave}: x", f'{clave}: "x"', f'{{"{clave}": "x"}}', f'{clave}: "true"',
                          f'{clave}: "0"', f"{clave}: {VALOR}", f'{{"{clave}": "{VALOR}"}}'):
                with self.subTest(texto=texto):
                    self.assertNotIn(VALOR, privacidad.redactar_secretos(texto))
                    self.assertTrue(privacidad.detectar_datos_privados(texto))

    def test_el_verbo_de_la_bandera_no_vale_dentro_de_otra_palabra(self):
        for clave in ("medusa_token", "causa_password", "chas_secret"):
            self.assertTrue(_al_guardar(clave), clave)

    def test_claves_legitimas(self):
        for clave in self.LEGITIMAS:
            self.assertFalse(_al_guardar(clave), clave)


class TestPegadoPorLaDerecha(_Fugas):
    def test_clave_con_algo_detras(self):
        for clave in ("password_confirmation", "passwordNuevo", "passwd_old", "contraseña_nueva", "secret_access",
                      "api_key_prod", "credential_helper", "credenciales_smtp"):
            for entrada in (f"{clave}={VALOR}", f'{{"{clave}": "{VALOR}"}}'):
                self.sin_rastro(entrada, VALOR)

    def test_contadores_y_frases_siguen_intactos(self):
        for texto in ("max_tokens: 4096", "bos_token_id: 151643", "la contraseña no es válida: revisa el llavero",
                      "the password was rejected: try again", "faltan credenciales para este proveedor"):
            with self.subTest(texto=texto):
                self.assertEqual(privacidad.sanear_texto(texto), texto)
                self.assertFalse(privacidad.detectar_datos_privados(texto))

    def test_host_local_con_algo_detras(self):
        for host in ("mac-casa.local-copia", "mac-casa.local%en0", "nas.lan-2", "pc.corp+1"):
            self.sin_rastro(f"no responde {host} ahora", host.split(".")[0])


class TestIdempotencia(unittest.TestCase):
    """Redactar dos veces da lo mismo que una (propiedad sobre combinaciones sembradas)."""

    TROZOS = ("Bearer", "bearer", " ", " ", " ", "***", ":", "=", ",", ".", ")", "(", '"', "'", "_", "-", VALOR,
              "token", "password", "contraseña", "Authorization", "Cookie", "https://", "huggingface.co/x", "@", "?",
              "&", "amp;", "lt;", "hf_", "sk-", "<credencial>", "<url>", "\n", "MI_VAR", "Basic", "abc", " el ")

    def test_redactar_dos_veces_no_cambia_nada(self):
        azar = random.Random(1208)
        casos = ["".join(azar.choice(self.TROZOS) for _ in range(azar.randint(1, 8))) for _ in range(6000)]
        casos += ["Bearer abc y más texto", "bearerCookie:x", "Bearer sk-Bearer ***", "&" + "amp;" * 12 + "lt;b",
                  "CookieAuthorization: x"]
        for funcion in (privacidad.redactar_secretos, privacidad.redactar_personal, privacidad.sanear_texto):
            for caso in casos:
                una = funcion(caso)
                self.assertEqual(funcion(una), una, f"{funcion.__name__}({caso!r})")

    def test_bearer_ya_redactado_no_se_vuelve_a_tocar(self):
        for texto in ("Bearer *** rechazada", "cabecera Bearer: *** y sigue", "bearer<credencial>"):
            with self.subTest(texto=texto):
                self.assertEqual(privacidad.redactar_secretos(texto), texto)


class TestCoste(unittest.TestCase):
    def test_30_kb_de_datos_pegados_por_debajo_de_0_3_s_de_cpu(self):
        for patron in ("xpassword:", "password_", "a_", "local_", ".local_", "a.local_", "_hf_", "xhf_", "sk-a", "xsk-",
                       "AKIA", "xAKIA", "eyJ", "_eyJ", "xBearer ", "bearer_", "_/Users", "x~/", "_.", "ip_1.",
                       "aa:", "Cookie_", "authorization_", "https_", ". A", "Bearer *** ", "https://a.", "https://x.co ",
                       "https://huggingface.co/a?b=1&", "a://", "&amp;", "credencial_"):
            texto = (patron * (30000 // len(patron) + 1))[:30000]
            for funcion in (privacidad.sanear_texto, privacidad.detectar_datos_privados):
                with self.subTest(patron=patron, funcion=funcion.__name__):
                    inicio = time.process_time()
                    funcion(texto)
                    self.assertLess(time.process_time() - inicio, 0.3)


if __name__ == "__main__":
    unittest.main()
