//! Pruebas de contrato para el verificador y las rutas de artefactos.

use std::fs;
use std::io::{Cursor, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use brida_nucleo::motores::{ErrorMotor, digest_archivo, red::Red};
use serde_json::{Value, json};

use brida_suministro::{
    ErrorSuministro, anotar_rueda_local, descargar_verificado, descargar_y_extraer,
    extraer_verificado, validar_promocion, verificar,
};

static SECUENCIA: AtomicU64 = AtomicU64::new(0);

trait DebeEstarBien<T> {
    fn con_contexto(self, contexto: &str) -> T;
}

impl<T, E: std::fmt::Debug> DebeEstarBien<T> for Result<T, E> {
    fn con_contexto(self, contexto: &str) -> T {
        match self {
            Ok(valor) => valor,
            Err(error) => panic!("{contexto}: {error:?}"),
        }
    }
}

impl<T> DebeEstarBien<T> for Option<T> {
    fn con_contexto(self, contexto: &str) -> T {
        match self {
            Some(valor) => valor,
            None => panic!("{contexto}"),
        }
    }
}

trait DebeFallar<T, E> {
    fn exigir_error(self, contexto: &str) -> E;
}

impl<T, E> DebeFallar<T, E> for Result<T, E> {
    fn exigir_error(self, contexto: &str) -> E {
        match self {
            Err(error) => error,
            Ok(_) => panic!("{contexto}"),
        }
    }
}

struct TempDir(PathBuf);

impl TempDir {
    fn nuevo() -> Self {
        let base = std::env::var_os("BRIDA_TMP")
            .map(PathBuf::from)
            .map_or_else(std::env::temp_dir, PathBuf::from);
        fs::create_dir_all(&base).con_contexto("BRIDA_TMP aislado");
        let ruta = base.join(format!(
            "ci-suministro-test-{}-{}",
            std::process::id(),
            SECUENCIA.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&ruta).con_contexto("directorio de prueba nuevo");
        Self(ruta)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn escribir_json(ruta: &Path, valor: &Value) {
    if let Some(padre) = ruta.parent() {
        fs::create_dir_all(padre).con_contexto("directorio de fixture");
    }
    fs::write(
        ruta,
        serde_json::to_vec_pretty(valor).con_contexto("JSON de fixture"),
    )
    .con_contexto("escritura de fixture");
}

fn fixture() -> (TempDir, String) {
    let tmp = TempDir::nuevo();
    let root = &tmp.0;
    let artifact = b"rueda de prueba";
    let artifact_path = root.join("artefacto.whl");
    fs::write(&artifact_path, artifact).con_contexto("artefacto sintético");
    let artifact_sha = digest_archivo(&artifact_path).con_contexto("digest del artefacto");
    let hash_dep = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    let lock = format!(
        "# brida-raiz id=omlx sha256_asset={artifact_sha} bytes={}\nomlx==0.8.4 \\\n    --hash=sha256:{artifact_sha}\nrequests==2.32.0 \\\n    --hash=sha256:{hash_dep}\n",
        artifact.len()
    );
    let lock_path = root.join("datos/suministro/locks/omlx.txt");
    fs::create_dir_all(lock_path.parent().con_contexto("padre del lock"))
        .con_contexto("carpeta locks");
    fs::write(&lock_path, &lock).con_contexto("lock sintético");
    let lock_sha = digest_archivo(&lock_path).con_contexto("digest del lock");
    escribir_json(
        &root.join("backend/gestor_modelos/motores.json"),
        &json!({"omlx":{"licencia":"Apache-2.0","origen":{"tipo":"github-release","repo":"jundot/omlx","ultima_verificada":"0.8.4","suministro":{"version":"0.8.4","commit":"bc55984ab090682c2ea90876f5e64afe5cfd67a4"}}}}),
    );
    escribir_json(
        &root.join("datos/suministro/manifiestos/omlx.json"),
        &json!({
            "schema":"brida.suministro/v1",
            "id":"omlx",
            "resolver":{"tipo":"github-release","repo":"jundot/omlx","tag":"v0.8.4","commit":"bc55984ab090682c2ea90876f5e64afe5cfd67a4","version":"0.8.4"},
            "artefacto":{"url":"https://github.com/jundot/omlx/releases/download/v0.8.4/omlx-0.8.4.whl","sha256_asset":artifact_sha,"bytes":artifact.len(),"formato":"wheel"},
            "raiz":{"paquete":"omlx","version":"0.8.4","en_lock":true},
            "lock":{"ruta":"datos/suministro/locks/omlx.txt","sha256":lock_sha},
            "sbom":{"ruta":"datos/suministro/sbom/omlx.cdx.json"},
            "licencia":"Apache-2.0"
        }),
    );
    escribir_json(
        &root.join("datos/suministro/sbom/omlx.cdx.json"),
        &json!({
            "bomFormat":"CycloneDX","specVersion":"1.5","serialNumber":"urn:uuid:00000000-0000-4000-8000-000000000001","version":1,
            "metadata":{"component":{"type":"application","name":"omlx","version":"0.8.4","purl":"pkg:generic/omlx@0.8.4","bom-ref":"pkg:generic/omlx@0.8.4","hashes":[{"alg":"SHA-256","content":artifact_sha}],"licenses":[{"expression":"Apache-2.0"}]}},
            "components":[
                {"type":"library","name":"omlx","version":"0.8.4","purl":"pkg:pypi/omlx@0.8.4","hashes":[{"alg":"SHA-256","content":artifact_sha}],"licenses":[{"expression":"Apache-2.0"}]},
                {"type":"library","name":"requests","version":"2.32.0","purl":"pkg:pypi/requests@2.32.0","hashes":[{"alg":"SHA-256","content":hash_dep}],"licenses":[{"expression":"Apache-2.0"}]}
            ]
        }),
    );
    escribir_json(
        &root.join("datos/suministro/NOTICE.runtimes.json"),
        &json!({"version":1,"componentes":[{"id":"motor:omlx","runtime_id":"omlx","nombre":"oMLX","tipo":"motor-externo","version":"0.8.4","licencia":"Apache-2.0","distribucion":"instalado-por-el-usuario","atribucion":true,"fuente":"jundot/omlx","revision":"bc55984ab090682c2ea90876f5e64afe5cfd67a4","nota":"Rueda de release verificada."}]}),
    );
    (tmp, artifact_sha)
}

fn fixture_comfyui() -> TempDir {
    let tmp = TempDir::nuevo();
    let root = &tmp.0;
    let artifact = b"archivo de fuente de ComfyUI";
    let artifact_path = root.join("artefacto.tar.gz");
    fs::write(&artifact_path, artifact).con_contexto("artefacto ComfyUI sintético");
    let artifact_sha = digest_archivo(&artifact_path).con_contexto("digest de ComfyUI");
    let commit = "96489a738aa2b10cf8505d63348543d5d9e0595a";
    let hash_dep = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    let lock = format!(
        "# brida-raiz id=comfyui sha256_asset={artifact_sha} bytes={}\nrequests==2.32.0 \\\n    --hash=sha256:{hash_dep}\n",
        artifact.len()
    );
    let lock_path = root.join("datos/suministro/locks/comfyui.txt");
    fs::create_dir_all(lock_path.parent().con_contexto("padre del lock"))
        .con_contexto("carpeta locks");
    fs::write(&lock_path, &lock).con_contexto("lock ComfyUI sintético");
    let lock_sha = digest_archivo(&lock_path).con_contexto("digest del lock");
    escribir_json(
        &root.join("backend/gestor_modelos/motores.json"),
        &json!({"comfyui":{"licencia":"GPL-3.0-only","origen":{"tipo":"github-tag","repo":"Comfy-Org/ComfyUI","etiqueta":"v0.48.0","commit":commit,"ultima_verificada":"0.48.0","suministro":{"version":"0.48.0","commit":commit}}}}),
    );
    escribir_json(
        &root.join("datos/suministro/manifiestos/comfyui.json"),
        &json!({
            "schema":"brida.suministro/v1",
            "id":"comfyui",
            "resolver":{"tipo":"github-tag","repo":"Comfy-Org/ComfyUI","tag":"v0.48.0","commit":commit,"version":"0.48.0"},
            "artefacto":{"url":format!("https://codeload.github.com/Comfy-Org/ComfyUI/tar.gz/{commit}"),"sha256_asset":artifact_sha,"bytes":artifact.len(),"formato":"source.tar.gz"},
            "lock":{"ruta":"datos/suministro/locks/comfyui.txt","sha256":lock_sha},
            "sbom":{"ruta":"datos/suministro/sbom/comfyui.cdx.json"},
            "licencia":"GPL-3.0-only"
        }),
    );
    escribir_json(
        &root.join("datos/suministro/sbom/comfyui.cdx.json"),
        &json!({
            "bomFormat":"CycloneDX","specVersion":"1.5","serialNumber":"urn:uuid:00000000-0000-4000-8000-000000000002","version":1,
            "metadata":{"component":{"type":"application","name":"comfyui","version":"0.48.0","purl":"pkg:generic/comfyui@0.48.0","bom-ref":"pkg:generic/comfyui@0.48.0","hashes":[{"alg":"SHA-256","content":artifact_sha}],"licenses":[{"expression":"GPL-3.0-only"}]}},
            "components":[
                {"type":"library","name":"requests","version":"2.32.0","purl":"pkg:pypi/requests@2.32.0","hashes":[{"alg":"SHA-256","content":hash_dep}],"licenses":[{"expression":"Apache-2.0"}]}
            ]
        }),
    );
    escribir_json(
        &root.join("datos/suministro/NOTICE.runtimes.json"),
        &json!({"version":1,"componentes":[{"id":"motor:comfyui","runtime_id":"comfyui","nombre":"ComfyUI","tipo":"motor-externo","version":"0.48.0","licencia":"GPL-3.0-only","distribucion":"instalado-por-el-usuario","atribucion":true,"fuente":"Comfy-Org/ComfyUI","revision":commit,"nota":"Artefacto de fuente fijado."}]}),
    );
    tmp
}

fn espera_fallo(resultado: Result<brida_suministro::Informe, ErrorSuministro>, parte: &str) {
    let error = resultado.exigir_error("la mutación debe fallar cerrada");
    assert!(error.mensaje.contains(parte), "{}", error.mensaje);
}

fn actualizar_lock_digest(root: &Path) {
    let ruta = root.join("datos/suministro/locks/omlx.txt");
    let digest = digest_archivo(&ruta).con_contexto("nuevo digest del lock");
    let ruta_manifest = root.join("datos/suministro/manifiestos/omlx.json");
    let mut m: Value = serde_json::from_slice(&fs::read(&ruta_manifest).con_contexto("manifest"))
        .con_contexto("JSON manifest");
    m["lock"]["sha256"] = json!(digest);
    escribir_json(&ruta_manifest, &m);
}

struct RedFalsa {
    cuerpo: Vec<u8>,
    falla: bool,
    llamadas: AtomicU64,
}

impl RedFalsa {
    fn nueva(cuerpo: Vec<u8>) -> Self {
        Self {
            cuerpo,
            falla: false,
            llamadas: AtomicU64::new(0),
        }
    }

    fn no_encontrado() -> Self {
        Self {
            cuerpo: Vec::new(),
            falla: true,
            llamadas: AtomicU64::new(0),
        }
    }
}

impl Red for RedFalsa {
    fn get_json(&self, _url: &str) -> Result<Value, ErrorMotor> {
        Err(ErrorMotor::red("respuesta simulada no disponible"))
    }

    fn get_bytes(&self, url: &str, _limite: usize) -> Result<(Vec<u8>, String), ErrorMotor> {
        if self.falla {
            return Err(ErrorMotor::red("HTTP 404 simulado"));
        }
        Ok((self.cuerpo.clone(), url.to_owned()))
    }

    fn abrir(&self, _url: &str, _plazo: std::time::Duration) -> Result<Box<dyn Read>, ErrorMotor> {
        self.llamadas.fetch_add(1, Ordering::Relaxed);
        if self.falla {
            return Err(ErrorMotor::red("HTTP 404 simulado"));
        }
        Ok(Box::new(Cursor::new(self.cuerpo.clone())))
    }

    fn post_json(&self, _url: &str, _cuerpo: &Value) -> Result<Value, ErrorMotor> {
        Err(ErrorMotor::red("respuesta simulada no disponible"))
    }
}

fn zip_sintetico() -> Vec<u8> {
    let mut archivo = zip::ZipWriter::new(Cursor::new(Vec::new()));
    archivo
        .start_file("contenido/ok.txt", zip::write::SimpleFileOptions::default())
        .con_contexto("entrada zip sintética");
    archivo
        .write_all(b"contenido verificado")
        .con_contexto("escritura zip sintética");
    archivo
        .finish()
        .con_contexto("finalizar zip sintético")
        .into_inner()
}

#[test]
fn los_manifiestos_de_brida_coinciden_con_el_catalogo_y_sus_inventarios() {
    let raiz = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let raiz = raiz.canonicalize().con_contexto("raíz del repositorio");
    let ids = brida_suministro::IDS.map(str::to_owned);
    let informe = verificar(&raiz, &ids).con_contexto("suministro de los motores registrados");
    assert_eq!(informe.ids, ids);
    if informe.licencias_desconocidas > 0 {
        let error = validar_promocion(&informe)
            .exigir_error("una licencia sin identificar bloquea la publicación");
        assert_eq!(error.codigo, 3);
    }
}

#[test]
fn fixture_minima_verifica_con_ids_explicitos() {
    let (tmp, _) = fixture();
    let ids = vec!["omlx".to_owned()];
    let informe = verificar(&tmp.0, &ids).con_contexto("fixture válido");
    assert_eq!(informe.ids, ids);
    assert_eq!(informe.paquetes, 2);
    assert_eq!(informe.licencias_desconocidas, 0);
}

#[test]
fn h4_comfyui_exige_gpl_3_only_en_catalogo_manifest_y_notice() {
    let tmp = fixture_comfyui();
    let ids = ["comfyui".to_owned()];
    verificar(&tmp.0, &ids).con_contexto("ComfyUI con licencia canónica");

    let tmp = fixture_comfyui();
    let catalogo_path = tmp.0.join("backend/gestor_modelos/motores.json");
    let mut catalogo: Value =
        serde_json::from_slice(&fs::read(&catalogo_path).con_contexto("catálogo"))
            .con_contexto("JSON del catálogo");
    catalogo["comfyui"]["licencia"] = json!("GPL-3.0");
    escribir_json(&catalogo_path, &catalogo);
    let error = verificar(&tmp.0, &ids).exigir_error("catálogo debe rechazar GPL-3.0 ambiguo");
    assert!(error.mensaje.contains("GPL-3.0-only"));

    let tmp = fixture_comfyui();
    let manifest_path = tmp.0.join("datos/suministro/manifiestos/comfyui.json");
    let mut manifest: Value =
        serde_json::from_slice(&fs::read(&manifest_path).con_contexto("manifiesto"))
            .con_contexto("JSON del manifiesto");
    manifest["licencia"] = json!("GPL-3.0");
    escribir_json(&manifest_path, &manifest);
    let error = verificar(&tmp.0, &ids).exigir_error("manifiesto debe rechazar GPL-3.0 ambiguo");
    assert!(error.mensaje.contains("GPL-3.0-only"));

    let tmp = fixture_comfyui();
    let notice_path = tmp.0.join("datos/suministro/NOTICE.runtimes.json");
    let mut notice: Value = serde_json::from_slice(&fs::read(&notice_path).con_contexto("NOTICE"))
        .con_contexto("JSON del NOTICE");
    notice["componentes"][0]["licencia"] = json!("GPL-3.0");
    escribir_json(&notice_path, &notice);
    let error = verificar(&tmp.0, &ids).exigir_error("NOTICE debe rechazar GPL-3.0 ambiguo");
    assert!(error.mensaje.contains("GPL-3.0-only"));
}

#[test]
fn sbom_rechaza_excepcion_spdx_desconocida_y_licencia_raiz_adicional() {
    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/sbom/omlx.cdx.json");
    let mut sbom: Value =
        serde_json::from_slice(&fs::read(&ruta).con_contexto("SBOM")).con_contexto("JSON del SBOM");
    sbom["components"][0]["licenses"][0]["expression"] =
        json!("Apache-2.0 WITH Excepcion-inventada");
    escribir_json(&ruta, &sbom);
    let error = verificar(&tmp.0, &["omlx".to_owned()])
        .exigir_error("una excepción ajena a SPDX no puede cerrar la licencia");
    assert!(error.mensaje.contains("LicenseRef-Desconocida"));

    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/sbom/omlx.cdx.json");
    let mut sbom: Value =
        serde_json::from_slice(&fs::read(&ruta).con_contexto("SBOM")).con_contexto("JSON del SBOM");
    sbom["metadata"]["component"]["licenses"]
        .as_array_mut()
        .con_contexto("licencias del runtime")
        .push(json!({"expression":"NOASSERTION"}));
    escribir_json(&ruta, &sbom);
    let error = verificar(&tmp.0, &["omlx".to_owned()])
        .exigir_error("el runtime raíz no puede ocultar otra licencia");
    assert!(error.mensaje.contains("licencia raíz"));
}

#[test]
fn h_r3_1_subconjunto_explicito_ignora_filas_notice_de_otros_turnos() {
    let (tmp, _) = fixture();
    let notice_path = tmp.0.join("datos/suministro/NOTICE.runtimes.json");
    let mut notice: Value = serde_json::from_slice(&fs::read(&notice_path).con_contexto("NOTICE"))
        .con_contexto("JSON del NOTICE");
    notice["componentes"]
        .as_array_mut()
        .con_contexto("filas NOTICE")
        .push(json!({
            "id":"motor:mlx-vlm","runtime_id":"mlx-vlm","nombre":"MLX VLM",
            "tipo":"motor-externo","version":"0.8.4","licencia":"MIT",
            "distribucion":"instalado-por-el-usuario","atribucion":true,
            "fuente":"Neywa-Labs/mlx-vlm",
            "revision":"b82faa78dad64ace8a3d748731fbebd0ab6b0121"
        }));
    notice["componentes"]
        .as_array_mut()
        .con_contexto("filas NOTICE")
        .push(json!({"runtime_id":"mlx-vlm","licencia":"NOASSERTION"}));
    escribir_json(&notice_path, &notice);

    let informe = verificar(&tmp.0, &["omlx".to_owned()])
        .con_contexto("el turno verifica su subconjunto aunque NOTICE tenga otros IDs");
    assert_eq!(informe.ids, ["omlx"]);
    assert_eq!(informe.paquetes, 2);
    espera_fallo(verificar(&tmp.0, &[]), "IDs explícitos");
}

#[test]
fn h6_lock_ausente_y_byte_alterado_fallan() {
    let (tmp, _) = fixture();
    fs::remove_file(tmp.0.join("datos/suministro/locks/omlx.txt"))
        .con_contexto("quitar lock de mutación");
    let error = verificar(&tmp.0, &["omlx".to_owned()]).exigir_error("el lock ausente debe fallar");
    assert_eq!(error.codigo, 12, "el lock ausente tiene código estable");
    assert!(
        error.mensaje.contains("lock ausente"),
        "debe identificar que falta el lock: {}",
        error.mensaje
    );

    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/locks/omlx.txt");
    let mut bytes = fs::read(&ruta).con_contexto("leer lock");
    let ultimo_byte = bytes.last_mut().con_contexto("lock con contenido");
    *ultimo_byte = b'!';
    fs::write(&ruta, bytes).con_contexto("mutar byte del lock");
    let manifiesto: Value = serde_json::from_slice(
        &fs::read(tmp.0.join("datos/suministro/manifiestos/omlx.json"))
            .con_contexto("leer manifiesto para contrastar el lock"),
    )
    .con_contexto("JSON del manifiesto para contrastar el lock");
    let sha_lock_real = digest_archivo(&ruta).con_contexto("digest del lock mutado");
    assert_ne!(
        sha_lock_real,
        manifiesto["lock"]["sha256"]
            .as_str()
            .con_contexto("SHA declarado"),
        "la mutación debe cambiar el digest sin actualizar el manifiesto"
    );
    let error =
        verificar(&tmp.0, &["omlx".to_owned()]).exigir_error("el byte alterado debe fallar");
    assert_eq!(error.codigo, 13, "el lock alterado tiene código estable");
    assert!(
        error
            .mensaje
            .contains("el lock cambió sin actualizar el manifiesto"),
        "debe identificar el SHA divergente del lock: {}",
        error.mensaje
    );
}

#[test]
fn verificar_rechaza_version_del_catalogo_distinta_del_manifiesto() {
    let (tmp, _) = fixture();
    let catalogo_path = tmp.0.join("backend/gestor_modelos/motores.json");
    let mut catalogo: Value =
        serde_json::from_slice(&fs::read(&catalogo_path).con_contexto("catálogo"))
            .con_contexto("JSON del catálogo");
    catalogo["omlx"]["origen"]["suministro"]["version"] = json!("0.8.5");
    escribir_json(&catalogo_path, &catalogo);

    let error = verificar(&tmp.0, &["omlx".to_owned()])
        .exigir_error("verificar compara la versión del catálogo con la del manifiesto");
    assert!(error.mensaje.contains("motor omlx"));
    assert!(error.mensaje.contains("0.8.5"));
    assert!(error.mensaje.contains("0.8.4"));
}

#[test]
fn verificar_rechaza_commit_del_catalogo_distinto_del_manifiesto() {
    let (tmp, _) = fixture();
    let catalogo_path = tmp.0.join("backend/gestor_modelos/motores.json");
    let mut catalogo: Value =
        serde_json::from_slice(&fs::read(&catalogo_path).con_contexto("catálogo"))
            .con_contexto("JSON del catálogo");
    catalogo["omlx"]["origen"]["suministro"]["commit"] =
        json!("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
    escribir_json(&catalogo_path, &catalogo);

    let error = verificar(&tmp.0, &["omlx".to_owned()])
        .exigir_error("verificar compara el commit del catálogo con el del manifiesto");
    assert!(error.mensaje.contains("motor omlx"));
    assert!(
        error
            .mensaje
            .contains("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    );
    assert!(
        error
            .mensaje
            .contains("bc55984ab090682c2ea90876f5e64afe5cfd67a4")
    );
}

#[test]
fn manifiesto_sin_digest_y_url_fuera_de_allowlist_fallan() {
    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/manifiestos/omlx.json");
    let mut m: Value = serde_json::from_slice(&fs::read(&ruta).con_contexto("manifest"))
        .con_contexto("JSON manifest");
    m["artefacto"]
        .as_object_mut()
        .con_contexto("objeto artefacto")
        .remove("sha256_asset");
    escribir_json(&ruta, &m);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "sha256_asset");

    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/manifiestos/omlx.json");
    let mut m: Value = serde_json::from_slice(&fs::read(&ruta).con_contexto("manifest"))
        .con_contexto("JSON manifest");
    m["artefacto"]["url"] = json!("https://evil.example/omlx.whl");
    escribir_json(&ruta, &m);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "allowlist");

    let (tmp, _) = fixture();
    let catalogo_path = tmp.0.join("backend/gestor_modelos/motores.json");
    let mut catalogo: Value =
        serde_json::from_slice(&fs::read(&catalogo_path).con_contexto("catálogo"))
            .con_contexto("JSON del catálogo");
    catalogo["omlx"]["origen"]["repo"] = json!("attacker/omlx");
    escribir_json(&catalogo_path, &catalogo);
    let ruta = tmp.0.join("datos/suministro/manifiestos/omlx.json");
    let mut manifest: Value = serde_json::from_slice(&fs::read(&ruta).con_contexto("manifest"))
        .con_contexto("JSON manifest");
    manifest["resolver"]["repo"] = json!("attacker/omlx");
    manifest["artefacto"]["url"] =
        json!("https://github.com/attacker/omlx/releases/download/v0.8.4/omlx-0.8.4.whl");
    escribir_json(&ruta, &manifest);
    espera_fallo(
        verificar(&tmp.0, &["omlx".to_owned()]),
        "fuera de allowlist",
    );
}

#[test]
fn dependencia_vcs_flotante_y_digest_raiz_divergente_fallan() {
    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/locks/omlx.txt");
    let lock = fs::read_to_string(&ruta).con_contexto("lock");
    fs::write(
        &ruta,
        format!("{lock}demo @ git+https://github.com/acme/demo@main\n"),
    )
    .con_contexto("mutar VCS flotante");
    actualizar_lock_digest(&tmp.0);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "VCS");

    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/manifiestos/omlx.json");
    let mut m: Value = serde_json::from_slice(&fs::read(&ruta).con_contexto("manifest"))
        .con_contexto("JSON manifest");
    m["artefacto"]["sha256_asset"] =
        json!("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
    escribir_json(&ruta, &m);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "brida-raiz");
}

#[test]
fn h1_descarga_y_extrae_el_mismo_archivo_con_una_sola_consulta() {
    let tmp = TempDir::nuevo();
    let bytes = zip_sintetico();
    let paquete = tmp.0.join("artefacto.whl");
    fs::write(&paquete, &bytes).con_contexto("guardar archivo para digest");
    let sha = digest_archivo(&paquete).con_contexto("digest del zip sintético");
    fs::remove_file(&paquete).con_contexto("quitar copia usada para digest");
    let salida = tmp.0.join("descarga.whl");
    let destino = tmp.0.join("extraido");
    let red = RedFalsa::nueva(bytes.clone());

    let extraido = descargar_y_extraer(
        &red,
        "https://files.pythonhosted.org/packages/demo.whl",
        &sha,
        u64::try_from(bytes.len()).con_contexto("tamaño de archivo dentro de u64"),
        &salida,
        &destino,
    )
    .con_contexto("el archivo descargado verificado se extrae");

    assert_eq!(extraido, destino);
    assert_eq!(
        red.llamadas.load(Ordering::Relaxed),
        1,
        "solo hay una consulta de origen"
    );
    assert_eq!(
        fs::read(destino.join("contenido/ok.txt")).con_contexto("contenido extraído"),
        b"contenido verificado"
    );
    assert_eq!(
        digest_archivo(&salida).con_contexto("el archivo verificado se conserva"),
        sha
    );
}

#[test]
fn h7_404_y_digest_erroneo_no_persisten_artefactos() {
    let tmp = TempDir::nuevo();
    let salida = tmp.0.join("scratch/nivel1/nivel2/no-descargar.whl");
    let red = RedFalsa::no_encontrado();
    let error = descargar_verificado(
        &red,
        "https://files.pythonhosted.org/packages/demo.whl",
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        10,
        &salida,
    )
    .exigir_error("un 404 debe fallar");
    assert_eq!(error.codigo, 19);
    assert!(!salida.exists(), "un 404 no debe persistir un archivo");
    assert!(
        !tmp.0.join("scratch/nivel1").exists(),
        "RESIDUO: tras un 404 no quedan carpetas creadas para la salida"
    );

    let red = RedFalsa::nueva(b"cuerpo de archivo".to_vec());
    let error = descargar_verificado(
        &red,
        "https://files.pythonhosted.org/packages/demo.whl",
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        17,
        &salida,
    )
    .exigir_error("un digest divergente debe fallar");
    assert_eq!(error.codigo, 19);
    assert!(
        !salida.exists(),
        "un archivo no verificado no debe quedar publicado"
    );
    let entradas = fs::read_dir(&tmp.0).con_contexto("listar scratch").count();
    assert_eq!(entradas, 0, "no quedan temporales de descarga");
}

#[cfg(unix)]
#[test]
fn h7_salida_rechaza_enlace_y_travesia_antes_de_crear_fuera_del_scratch() {
    let tmp = TempDir::nuevo();
    let hermano = TempDir::nuevo();
    let fuera = hermano.0.clone();
    let enlace = tmp.0.join("enlace");
    std::os::unix::fs::symlink(&fuera, &enlace).con_contexto("enlace de fixture");

    let contenido = b"artefacto";
    let fuente_falsa = tmp.0.join("fuente-falsa.whl");
    fs::write(&fuente_falsa, contenido).con_contexto("artefacto de red sintética");
    let sha = digest_archivo(&fuente_falsa).con_contexto("digest del artefacto de red sintética");
    let bytes =
        u64::try_from(contenido.len()).con_contexto("tamaño del artefacto de red sintética");
    let red = RedFalsa::nueva(contenido.to_vec());
    let salida_enlace = enlace.join("nuevo/archivo.whl");
    let resultado = descargar_verificado(
        &red,
        "https://files.pythonhosted.org/packages/demo.whl",
        &sha,
        bytes,
        &salida_enlace,
    );
    assert!(
        !fuera.join("nuevo").exists(),
        "la salida no crea carpetas fuera de BRIDA_TMP"
    );
    let error = resultado
        .exigir_error("un padre enlazado fuera de BRIDA_TMP debe fallar antes de escribir");
    assert_eq!(error.codigo, 18);
    assert_eq!(red.llamadas.load(Ordering::Relaxed), 0);

    let salida_travesia = tmp
        .0
        .join(format!("../../nombre-inexistente-{}", std::process::id()))
        .join("archivo.whl");
    let error = descargar_verificado(
        &red,
        "https://files.pythonhosted.org/packages/demo.whl",
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        9,
        &salida_travesia,
    )
    .exigir_error("un '..' debe fallar antes de preparar carpetas");
    assert_eq!(error.codigo, 18);
    assert!(
        !salida_travesia.exists(),
        "'..' no crea carpetas fuera de BRIDA_TMP"
    );
    assert_eq!(red.llamadas.load(Ordering::Relaxed), 0);
}

#[test]
fn bytes_divergentes_con_sha_correcto_fallan_en_descarga_y_extraccion() {
    let tmp = TempDir::nuevo();
    let contenido = zip_sintetico();
    let fuente = tmp.0.join("fuente.whl");
    fs::write(&fuente, &contenido).con_contexto("escribir rueda sintética válida");
    let sha = digest_archivo(&fuente).con_contexto("digest correcto del artefacto");
    let bytes_reales = u64::try_from(contenido.len()).con_contexto("tamaño del artefacto");
    let bytes_declarados = bytes_reales + 1;

    let salida = tmp.0.join("descarga.whl");
    let red = RedFalsa::nueva(contenido);
    let error = descargar_verificado(
        &red,
        "https://files.pythonhosted.org/packages/demo.whl",
        &sha,
        bytes_declarados,
        &salida,
    )
    .exigir_error("la descarga rechaza bytes divergentes aunque el SHA sea correcto");
    assert_eq!(error.codigo, 15);
    assert!(
        !salida.exists(),
        "la descarga no publica un artefacto divergente"
    );

    let destino = tmp.0.join("extraido");
    let error = extraer_verificado(&fuente, &sha, bytes_declarados, &destino)
        .exigir_error("la extracción rechaza bytes divergentes aunque el SHA sea correcto");
    assert_eq!(error.codigo, 15);
    assert!(
        !destino.exists(),
        "la extracción no deja una carpeta parcial"
    );
}

#[test]
fn h2_rueda_local_registra_no_reproducible_y_hash_resultante() {
    let tmp = TempDir::nuevo();
    let rueda = tmp.0.join("motor-0.1.0.whl");
    fs::write(&rueda, b"rueda local construida").con_contexto("rueda sintética");
    let recibo = tmp.0.join("rueda-local.json");
    let valor = anotar_rueda_local(&rueda, &recibo).con_contexto("recibo local");
    assert_eq!(valor["metodo"], "rueda-local");
    assert_eq!(valor["reproducible"], false);
    assert_eq!(
        valor["sha256"],
        digest_archivo(&rueda).con_contexto("digest local")
    );
    assert_eq!(
        valor["bytes"],
        fs::metadata(&rueda).con_contexto("tamaño local").len()
    );
    assert_eq!(
        serde_json::from_slice::<Value>(&fs::read(recibo).con_contexto("leer recibo"))
            .con_contexto("JSON de recibo"),
        valor
    );
}

#[test]
fn h6_lock_sin_hash_falla_aunque_se_actualice_su_digest() {
    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/locks/omlx.txt");
    let manifest: Value = serde_json::from_slice(
        &fs::read(tmp.0.join("datos/suministro/manifiestos/omlx.json")).con_contexto("manifest"),
    )
    .con_contexto("JSON manifest");
    let sha = manifest["artefacto"]["sha256_asset"]
        .as_str()
        .con_contexto("sha del artefacto");
    let bytes = manifest["artefacto"]["bytes"]
        .as_u64()
        .con_contexto("tamaño del artefacto");
    fs::write(
        &ruta,
        format!(
            "# brida-raiz id=omlx sha256_asset={sha} bytes={bytes}\nomlx==0.8.4\nrequests==2.32.0\n"
        ),
    )
    .con_contexto("quitar hashes del lock");
    actualizar_lock_digest(&tmp.0);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "hash");
}

#[test]
fn h6_lock_con_paquete_duplicado_falla_cerrado() {
    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/locks/omlx.txt");
    let lock = fs::read_to_string(&ruta).con_contexto("lock");
    let hash_dep = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    fs::write(
        &ruta,
        format!("{lock}requests==2.32.0 \\\n    --hash=sha256:{hash_dep}\n"),
    )
    .con_contexto("duplicar paquete en el lock");
    actualizar_lock_digest(&tmp.0);
    espera_fallo(
        verificar(&tmp.0, &["omlx".to_owned()]),
        "paquetes duplicados",
    );
}

#[test]
fn tags_flotantes_y_ids_vacios_fallan() {
    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/manifiestos/omlx.json");
    let mut manifest: Value = serde_json::from_slice(&fs::read(&ruta).con_contexto("manifest"))
        .con_contexto("JSON manifest");
    manifest["resolver"]["tag"] = json!("main");
    escribir_json(&ruta, &manifest);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "flotante");

    let (tmp, _) = fixture();
    espera_fallo(verificar(&tmp.0, &[]), "IDs explícitos");
}

#[test]
fn licencia_desconocida_se_verifica_pero_bloquea_promocion_en_api_y_cli() {
    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/sbom/omlx.cdx.json");
    let mut sbom: Value =
        serde_json::from_slice(&fs::read(&ruta).con_contexto("SBOM")).con_contexto("JSON SBOM");
    sbom["components"][1]["licenses"] = json!([{"expression":"LicenseRef-Desconocida"}]);
    sbom["components"][1]["properties"] =
        json!([{"name":"brida:fuente-licencia","value":"desconocida; bloquea la publicación"}]);
    escribir_json(&ruta, &sbom);
    let informe =
        verificar(&tmp.0, &["omlx".to_owned()]).con_contexto("inventario estructural válido");
    assert_eq!(informe.licencias_desconocidas, 1);
    let error = validar_promocion(&informe).exigir_error("la promoción debe quedar bloqueada");
    assert_eq!(error.codigo, 3);
    assert!(error.mensaje.contains("promoción bloqueada"));
    let resultado = std::process::Command::new(env!("CARGO_BIN_EXE_brida-suministro"))
        .args(["promover", "--root"])
        .arg(&tmp.0)
        .args(["--ids", "omlx"])
        .output()
        .con_contexto("CLI del verificador");
    assert_eq!(resultado.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&resultado.stderr).contains("promoción bloqueada"));
    let resultado = std::process::Command::new(env!("CARGO_BIN_EXE_brida-suministro"))
        .args(["verificar", "--root"])
        .arg(&tmp.0)
        .args(["--ids", "omlx"])
        .output()
        .con_contexto("CLI de verificación estructural");
    assert_eq!(resultado.status.code(), Some(0));
    assert!(String::from_utf8_lossy(&resultado.stdout).contains("Publicación bloqueada"));

    let resultado = std::process::Command::new(env!("CARGO_BIN_EXE_brida-suministro"))
        .args(["verificar", "--root"])
        .arg(&tmp.0)
        .args(["--ids", ""])
        .output()
        .con_contexto("CLI con subconjunto vacío");
    assert_eq!(resultado.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&resultado.stderr).contains("IDs explícitos"));
}

#[test]
fn sbom_con_purl_o_hash_divergente_falla_cerrado() {
    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/sbom/omlx.cdx.json");
    let mut sbom: Value =
        serde_json::from_slice(&fs::read(&ruta).con_contexto("SBOM")).con_contexto("JSON SBOM");
    sbom["serialNumber"] = json!("urn:uuid:no-es-uuid");
    escribir_json(&ruta, &sbom);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "CycloneDX 1.5");

    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/sbom/omlx.cdx.json");
    let mut sbom: Value =
        serde_json::from_slice(&fs::read(&ruta).con_contexto("SBOM")).con_contexto("JSON SBOM");
    sbom["components"][1]["purl"] = json!("pkg:pypi/otra@2.32.0");
    escribir_json(&ruta, &sbom);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "purl no coincide");

    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/sbom/omlx.cdx.json");
    let mut sbom: Value =
        serde_json::from_slice(&fs::read(&ruta).con_contexto("SBOM")).con_contexto("JSON SBOM");
    sbom["components"][1]["hashes"][0]["content"] = json!("a".repeat(64));
    escribir_json(&ruta, &sbom);
    espera_fallo(
        verificar(&tmp.0, &["omlx".to_owned()]),
        "no inventaría exactamente el lock",
    );

    let (tmp, _) = fixture();
    let ruta = tmp.0.join("datos/suministro/sbom/omlx.cdx.json");
    let mut sbom: Value =
        serde_json::from_slice(&fs::read(&ruta).con_contexto("SBOM")).con_contexto("JSON SBOM");
    sbom["metadata"]["component"]["hashes"][0]["content"] = json!("b".repeat(64));
    escribir_json(&ruta, &sbom);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "sha256_asset");
}

#[test]
fn license_ref_exige_propiedad_exacta_y_notice_coherente() {
    let (tmp, _) = fixture();
    let sbom_path = tmp.0.join("datos/suministro/sbom/omlx.cdx.json");
    let mut sbom: Value = serde_json::from_slice(&fs::read(&sbom_path).con_contexto("SBOM"))
        .con_contexto("JSON SBOM");
    sbom["components"][1]["licenses"] = json!([{"expression":"LicenseRef-Desconocida"}]);
    sbom["components"][1]["properties"] =
        json!([{"name":"brida:fuente-licencia","value":"otra fuente"}]);
    escribir_json(&sbom_path, &sbom);
    espera_fallo(
        verificar(&tmp.0, &["omlx".to_owned()]),
        "debe bloquear la publicación",
    );

    let (tmp, _) = fixture();
    let notice_path = tmp.0.join("datos/suministro/NOTICE.runtimes.json");
    let mut notice: Value = serde_json::from_slice(&fs::read(&notice_path).con_contexto("NOTICE"))
        .con_contexto("JSON NOTICE");
    notice["componentes"][0]["tipo"] = json!("dependencia");
    escribir_json(&notice_path, &notice);
    espera_fallo(verificar(&tmp.0, &["omlx".to_owned()]), "motor-externo");
}

#[test]
fn salida_de_descarga_debe_ser_absoluta_y_quedar_bajo_brida_tmp() {
    let _tmp = TempDir::nuevo();
    let red = RedFalsa::nueva(b"demo".to_vec());
    let digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    let relativa = Path::new("relativa.whl");
    let error = descargar_verificado(
        &red,
        "https://files.pythonhosted.org/packages/demo.whl",
        digest,
        4,
        relativa,
    )
    .exigir_error("la ruta relativa se rechaza");
    assert_eq!(error.codigo, 18);
}

#[test]
fn extraccion_rechaza_archivo_local_con_hash_divergente() {
    let tmp = TempDir::nuevo();
    let archivo = tmp.0.join("artefacto.whl");
    fs::write(&archivo, zip_sintetico()).con_contexto("zip sintético");
    let destino = tmp.0.join("destino");
    let error = extraer_verificado(
        &archivo,
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        fs::metadata(&archivo).con_contexto("tamaño").len(),
        &destino,
    )
    .exigir_error("un SHA divergente debe fallar antes de extraer");
    assert_eq!(error.codigo, 15);
    assert!(!destino.exists(), "la extracción no deja estado parcial");
}
