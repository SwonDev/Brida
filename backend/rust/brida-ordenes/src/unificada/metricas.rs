//! Métricas en memoria (formato Prometheus) para la API local unificada.
//!
//! Contadores en proceso con etiquetas de cardinalidad fija. No persiste nada en disco.

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::sync::Mutex;

#[derive(Debug, Default)]
struct EstadisticasRuta {
    peticiones: u64,
    duracion: f64,
    ttft: f64,
    ttft_n: u64,
    toks: f64,
    toks_n: u64,
}

#[derive(Debug, Default)]
struct EstadoMetricas {
    rutas: BTreeMap<String, EstadisticasRuta>,
    codigos: BTreeMap<(String, String), u64>,
    tokens_prompt: u64,
    tokens_completion: u64,
}

/// Datos de una petición terminada para registrar en [`Metricas`].
#[derive(Debug, Clone, Copy)]
pub(crate) struct MuestraMetrica<'a> {
    pub(crate) ruta: &'a str,
    pub(crate) codigo: u16,
    pub(crate) duracion: f64,
    pub(crate) ttft: Option<f64>,
    pub(crate) prompt: Option<u64>,
    pub(crate) completion: Option<u64>,
    pub(crate) toks_por_s: Option<f64>,
}

/// Contadores de la API unificada protegidos por mutex.
#[derive(Debug, Default)]
pub(crate) struct Metricas {
    estado: Mutex<EstadoMetricas>,
}

impl Metricas {
    /// Crea un colector de métricas vacío.
    pub(crate) fn nueva() -> Self {
        Self::default()
    }

    /// Registra una petición finalizada en los contadores y resúmenes.
    pub(crate) fn registrar(&self, muestra: MuestraMetrica<'_>) {
        let Ok(mut estado) = self.estado.lock() else {
            return;
        };
        let clave_cod = (muestra.ruta.to_owned(), muestra.codigo.to_string());
        *estado.codigos.entry(clave_cod).or_insert(0) += 1;

        let est = estado.rutas.entry(muestra.ruta.to_owned()).or_default();
        est.peticiones += 1;
        est.duracion += muestra.duracion.max(0.0);
        if let Some(ttft) = muestra.ttft {
            est.ttft += ttft.max(0.0);
            est.ttft_n += 1;
        }
        if let Some(toks) = muestra.toks_por_s {
            est.toks += toks;
            est.toks_n += 1;
        }
        if let Some(prompt) = muestra.prompt
            && prompt > 0
        {
            estado.tokens_prompt = estado.tokens_prompt.saturating_add(prompt);
        }
        if let Some(completion) = muestra.completion
            && completion > 0
        {
            estado.tokens_completion = estado.tokens_completion.saturating_add(completion);
        }
    }

    /// Serializa las métricas en formato texto Prometheus 0.0.4, idéntico a `metricas.py`.
    pub(crate) fn prometheus(&self) -> String {
        let Ok(estado) = self.estado.lock() else {
            return String::new();
        };
        let mut out = String::with_capacity(1024);
        out.push_str(
            "# HELP unificada_requests_total Peticiones recibidas, por ruta y código.\n\
             # TYPE unificada_requests_total counter\n",
        );
        for ((ruta, cod), total) in &estado.codigos {
            let _ = writeln!(
                out,
                "unificada_requests_total{{ruta=\"{ruta}\",codigo=\"{cod}\"}} {total}"
            );
        }
        out.push_str(
            "# HELP unificada_request_duration_seconds Segundos de duración, por ruta.\n\
             # TYPE unificada_request_duration_seconds summary\n",
        );
        for (ruta, est) in &estado.rutas {
            let _ = writeln!(
                out,
                "unificada_request_duration_seconds_count{{ruta=\"{ruta}\"}} {}",
                est.peticiones
            );
            let _ = writeln!(
                out,
                "unificada_request_duration_seconds_sum{{ruta=\"{ruta}\"}} {:.6}",
                est.duracion
            );
        }
        out.push_str(
            "# HELP unificada_ttft_seconds Latencia hasta el primer token (segundos), por ruta.\n\
             # TYPE unificada_ttft_seconds summary\n",
        );
        for (ruta, est) in &estado.rutas {
            let _ = writeln!(
                out,
                "unificada_ttft_seconds_count{{ruta=\"{ruta}\"}} {}",
                est.ttft_n
            );
            let _ = writeln!(
                out,
                "unificada_ttft_seconds_sum{{ruta=\"{ruta}\"}} {:.6}",
                est.ttft
            );
        }
        out.push_str(
            "# HELP unificada_tok_per_s Tokens por segundo estimados, por ruta.\n\
             # TYPE unificada_tok_per_s summary\n",
        );
        for (ruta, est) in &estado.rutas {
            let _ = writeln!(
                out,
                "unificada_tok_per_s_count{{ruta=\"{ruta}\"}} {}",
                est.toks_n
            );
            let _ = writeln!(
                out,
                "unificada_tok_per_s_sum{{ruta=\"{ruta}\"}} {:.3}",
                est.toks
            );
        }
        out.push_str(
            "# HELP unificada_tokens_total Tokens procesados (prompt y completion).\n\
             # TYPE unificada_tokens_total counter\n",
        );
        let _ = writeln!(
            out,
            "unificada_tokens_total{{tipo=\"prompt\"}} {}",
            estado.tokens_prompt
        );
        let _ = writeln!(
            out,
            "unificada_tokens_total{{tipo=\"completion\"}} {}",
            estado.tokens_completion
        );
        out
    }
}

#[cfg(test)]
mod pruebas {
    use super::{Metricas, MuestraMetrica};

    #[test]
    fn formato_prometheus_coincide_con_python() {
        let m = Metricas::nueva();
        m.registrar(MuestraMetrica {
            ruta: "openai.chat",
            codigo: 200,
            duracion: 0.25,
            ttft: Some(0.05),
            prompt: Some(7),
            completion: Some(12),
            toks_por_s: Some(48.0),
        });
        m.registrar(MuestraMetrica {
            ruta: "desconocida",
            codigo: 404,
            duracion: 0.001,
            ttft: None,
            prompt: None,
            completion: None,
            toks_por_s: None,
        });
        let texto = m.prometheus();
        assert!(
            texto.contains("unificada_requests_total{ruta=\"desconocida\",codigo=\"404\"} 1\n"),
            "debe ordenar rutas alfabéticamente y contar 404: {texto}"
        );
        assert!(
            texto.contains("unificada_requests_total{ruta=\"openai.chat\",codigo=\"200\"} 1\n"),
            "debe contar 200 en openai.chat: {texto}"
        );
        assert!(
            texto.contains(
                "unificada_request_duration_seconds_sum{ruta=\"openai.chat\"} 0.250000\n"
            ),
            "duración con 6 decimales: {texto}"
        );
        assert!(
            texto.contains("unificada_ttft_seconds_sum{ruta=\"openai.chat\"} 0.050000\n"),
            "ttft con 6 decimales: {texto}"
        );
        assert!(
            texto.contains("unificada_tok_per_s_sum{ruta=\"openai.chat\"} 48.000\n"),
            "tok/s con 3 decimales: {texto}"
        );
        assert!(
            texto.ends_with(
                "unificada_tokens_total{tipo=\"prompt\"} 7\n\
                 unificada_tokens_total{tipo=\"completion\"} 12\n"
            ),
            "contadores de tokens al final: {texto}"
        );
    }
}
