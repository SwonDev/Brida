# Origen y licencia de las marcas

Los PNG se empaquetan en `Contents/Resources/Logos` (todos ≤ 256×256 px y
optimizados sin pérdida) y se muestran con `Image(nsImage:)`. Los resuelve
`LogoProveedor`: dado un identificador de modelo (`Qwen/Qwen3.8-27B`,
`sevren-ai/Embla1-4bit`, `hf:mlx-community/Kokoro-82M-bf16`), un nombre visible
o un identificador de motor (`NombreModelo.motoresConocidos`), elige el logo
oficial del proyecto o de la organización.

Uso nominativo exclusivo para identificar productos, organizaciones y motores
dentro de Brida; no implica afiliación ni patrocinio. Los derechos sobre las
marcas permanecen en sus titulares. Nunca se usan avatares personales de cuentas
individuales de GitHub o Hugging Face.

## 1. Logos de lobe-icons (45 archivos · licencia MIT)

Proceden de [lobe-icons](https://github.com/lobehub/lobe-icons) (licencia MIT),
redimensionados a 256×256 px:

- Variante color (`packages/static-png/dark/*-color.png`): `ai2.png`,
  `alibaba.png`, `antgroup.png`, `arcee.png`, `baidu.png`, `bytedance.png`,
  `civitai.png`, `claude.png`, `cohere.png`, `comfyui.png`, `deepseek.png`,
  `doubao.png`, `fireworks.png`, `gemini.png`, `gemma.png`, `google.png`,
  `huggingface.png`, `hunyuan.png`, `internlm.png`, `kling.png`, `luma.png`,
  `meta.png`, `microsoft.png`, `minimax.png`, `mistral.png`, `nvidia.png`,
  `openrouter.png`, `perplexity.png`, `qwen.png`, `sensenova.png`,
  `stability.png`, `stepfun.png`, `tencent.png`, `together.png`, `vllm.png`,
  `zhipu.png`.
- Variante monocroma / plantilla (`isTemplate = true` en claro y oscuro):
  `apple.png`, `baai.png`, `bfl.png`, `ibm.png`, `kimi.png`, `krea.png`,
  `liquid.png`, `ollama.png`, `openai.png`, `yi.png`.

Familias mapeadas a su fabricante oficial ya empaquetado:
- `hy4-flash`, `hy-mt3-*`, `pixal3d` → `tencent.png` (Tencent / TencentARC).
- `wan*`, `z_image*` → `alibaba.png` (Alibaba / Tongyi-MAI).
- `voxtral*` → `mistral.png` (Mistral AI).
- `whisper*` → `openai.png` (OpenAI).
- `egemma`, `embeddinggemma` → `gemma.png` (Google Gemma).
- `nemotron` → `nvidia.png` (NVIDIA).

## 2. Marcas oficiales de proyectos y organizaciones (32 archivos · uso nominativo)

### Fabricantes y familias de modelos

- `thinkingmachines.png` — Thinking Machines Lab (`https://thinkingmachines.ai/images/apple-touch-icon.png`, símbolo gráfico oficial sin texto, legible a 16–24 pt). Cubre Inkling 2 Mini y variantes.
- `rvc.png` — RVC-Project (`https://avatars.githubusercontent.com/u/131328897?v=4`, avatar oficial de la organización verificada vía `gh api orgs/RVC-Project`). Cubre RVC.
- `speridlabs.png` — Sperid Labs (`https://speridlabs.com/assets/logo-mark.svg`, marca del proyecto/organización). Cubre IDOL e `idol-sdk`.
- `hexgrad.png` — hexgrad (`https://huggingface.co/hexgrad`, organización). Cubre Kokoro 82M.
- `convai.png` — Convai Innovations (`https://huggingface.co/convaiinnovations`, organización). Cubre Laya multilingual y `laya-mlx`.
- `prismml.png` — PrismML (`https://github.com/PrismML-Eng.png?size=256`, organización, plantilla monocroma). Cubre Bonsai, Ternary-Bonsai y `llamacpp-prism`.
- `acestep.png` — ACE-Step (`https://github.com/ace-step.png?size=256`, organización). Cubre ACE-Step 1.5 y motor `acestep`.
- `map.png` — Multimodal Art Projection (`https://github.com/multimodal-art-projection.png?size=256`, organización). Cubre YuE / YuE2 y motor `yue`.
- `higurashi.png` — Higurashi AI (`https://github.com/higurashi-ai.png?size=256`, organización). Cubre Haru-4B y motor `haru-mlx`.
- `xinntao.png` — Real-ESRGAN (`https://raw.githubusercontent.com/xinntao/Real-ESRGAN/master/assets/realesrgan_logo.png`, marca del proyecto). Cubre Real-ESRGAN.
- `paddlepaddle.png` — PaddlePaddle (`https://huggingface.co/PaddlePaddle`, organización). Cubre PaddleOCR-VL-1.6.
- `edge0.png` — Edge0 (`https://huggingface.co/Edge0`, organización). Cubre Edge0-8B.
- `krafton.png` — KRAFTON (`https://huggingface.co/KRAFTON`, organización). Cubre Raon-1-mini.
- `atomicchat.png` — AtomicBot / AtomicChat (`https://github.com/AtomicBot-ai.png?size=256`, organización). Cubre AtomicChat y motor `atomic`.
- `gigachat.png` — Salute Developers / GigaChat (`https://github.com/salute-developers.png?size=256`, organización). Cubre GigaChat4 (`ai-sage`).
- `sevren.png` — Sevren AI (`https://sevren.ai/assets/favicon.svg`, marca de la organización). Cubre `sevren-ai/Embla1-4bit`.
- `alephalpha.png` — Aleph Alpha (`https://github.com/Aleph-Alpha.png?size=256`, organización; fondo blanco convertido a transparencia, plantilla monocroma). Cubre `Aleph-Alpha/Kolibri-1.1`.

### Motores de inferencia

- `llamacpp.png` — ggml-org (`https://github.com/ggml-org.png?size=256`, organización; fondo blanco convertido a transparencia, plantilla monocroma). Cubre `llamacpp`, `llama.cpp` y `whisper-cpp`.
- `omlx.png` — oMLX (`https://omlx.ai/images/icon-rounded-dark.svg`, marca del proyecto).
- `mlx.png` — MLX / ml-explore (`https://github.com/ml-explore.png?size=256`, organización).
- `mlxserve.png` — mlx-serve (`https://raw.githubusercontent.com/ddalcu/mlx-serve/main/app/appicon.png`, marca del proyecto).
- `mflux.png` — mflux-community (`https://github.com/mflux-community.png?size=256`, organización).
- `neywa.png` — Neywa Labs (`https://github.com/Neywa-Labs.png?size=256`, organización). Cubre `mlx-audio` y `mlx-vlm`.
- `fastvideo.png` — Hao AI Lab (`https://github.com/hao-ai-lab.png?size=256`, organización).
- `magnitude.png` — Magnitude (`https://github.com/magnitudedev.png?size=256`, organización).
- `megakernel.png` — megakernel-zoo (`https://raw.githubusercontent.com/dangxingyu/megakernel-zoo/main/assets/mark.svg`, marca del proyecto).
- `mtplx.png` — MTPLX (`https://mtplx.com/assets/apple-touch-icon.png`, marca del proyecto).
- `strata.png` — Strata (`https://raw.githubusercontent.com/Niko1221/Strata/main/app/desktop/src-tauri/icons/128x128%402x.png`, icono oficial del repositorio del proyecto Strata; la cuenta `Niko1221` es personal).
- `sdcpp.png` — stable-diffusion.cpp (`https://raw.githubusercontent.com/leejet/stable-diffusion.cpp/master/assets/logo.png`, marca del proyecto).
- `rapidmlx.png` — rapid-mlx (`https://huggingface.co/rapid-mlx`, organización).
- `splash.png` — incoai / splash (`https://github.com/incoai.png?size=256`, organización).

## 3. Sin logo de marca (glifo neutro de modalidad, sin archivo empaquetado)

- `seed-vc` (`Plachtaa/seed-vc`, glifo neutro de voz), `qwegn` (`qwegnai/qwegn`, glifo neutro de texto) y `ccore` (`ccore/CCORE-Web-Coder-4B`, glifo neutro de texto): carecen de logotipo oficial publicado; se muestran con un glifo de modalidad del sistema de iconos de Brida (`IconoBrida`) y tooltip «Sin logo oficial publicado», nunca con monograma ni avatar.
- `dreamshaper` y `lykon` (`Lykon/DreamShaper`, `DreamShaperXL`, glifo neutro de imagen): su ficha de Hugging Face solo publica una ilustración de portada, no un logotipo de marca; se muestran con el mismo glifo neutro de imagen, sin archivo empaquetado.
