use std::collections::BTreeMap;
use wallpaper_plugin_sdk::*;

pub struct SuperResolutionPlugin;

fn localized(entries: [(&str, &str); 12]) -> BTreeMap<String, String> {
    entries
        .into_iter()
        .map(|(k, v)| (k.into(), v.into()))
        .collect()
}

impl Plugin for SuperResolutionPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.processor.super-resolution",
            "Still Super Resolution",
            env!("CARGO_PKG_VERSION"),
            "Still",
            "CPU spatial enhancement, optional neural restoration, and opt-in API generative outpainting",
            Vec::<String>::new(),
        );
        manifest.api_version = IMAGE_ENHANCEMENT_API_VERSION.into();
        manifest
    }
    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema::default()
    }
    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema::default()
    }
    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities::default()
    }
    fn validate_config(&self, _: &BTreeMap<String, serde_json::Value>) -> Result<(), PluginError> {
        Ok(())
    }
    fn image_processor(&self) -> Option<ImageProcessorDescription> {
        let resources = [
            (
                "windows",
                "x86_64",
                "windows",
                "abc02804e17982a3be33675e4d471e91ea374e65b70167abc09e31acb412802d",
            ),
            (
                "linux",
                "x86_64",
                "ubuntu",
                "e5aa6eb131234b87c0c51f82b89390f5e3e642b7b70f2b9bbe95b6a285a40c96",
            ),
            (
                "macos",
                "x86_64",
                "macos",
                "e0ad05580abfeb25f8d8fb55aaf7bedf552c375b5b4d9bd3c8d59764d2cc333a",
            ),
            (
                "macos",
                "aarch64",
                "macos",
                "e0ad05580abfeb25f8d8fb55aaf7bedf552c375b5b4d9bd3c8d59764d2cc333a",
            ),
        ]
        .into_iter()
        .map(|(os, arch, asset, sha)| InferenceResource {
            os: os.into(),
            arch: arch.into(),
            url: format!(
                "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesrgan-ncnn-vulkan-20220424-{asset}.zip"
            ),
            sha256: sha.into(),
            executable: if os == "windows" {
                "realesrgan-ncnn-vulkan.exe"
            } else {
                "realesrgan-ncnn-vulkan"
            }
            .into(),
        })
        .collect();
        Some(ImageProcessorDescription {
            options: vec![
                ImageProcessingOption {
                    id: "upscale-outpaint".into(),
                    label: localized([
                        ("en", "Neural enhancement + AI outpainting"),
                        ("zh", "神经增强 + AI 扩图"),
                        ("zh-Hant", "神經增強 + AI 擴圖"),
                        ("ja", "ニューラル高画質化 + AI 拡張"),
                        ("ko", "신경망 향상 + AI 확장"),
                        ("de", "Neuronale Verbesserung + KI-Erweiterung"),
                        ("fr", "Amélioration neuronale + extension IA"),
                        ("es", "Mejora neuronal + expansión IA"),
                        ("pt", "Aprimoramento neural + expansão IA"),
                        ("it", "Miglioramento neurale + espansione IA"),
                        ("ru", "Нейроулучшение + ИИ-дорисовка"),
                        ("ar", "تحسين عصبي + توسيع بالذكاء الاصطناعي"),
                    ]),
                    description: localized([
                        (
                            "en",
                            "Requires an explicitly configured inpainting API; generates missing canvas regions for the target display",
                        ),
                        (
                            "zh",
                            "需要主动配置支持局部重绘的 API；生成缺失画面以适配目标显示器",
                        ),
                        (
                            "zh-Hant",
                            "需要主動設定支援局部重繪的 API；生成缺失畫面以適配目標顯示器",
                        ),
                        (
                            "ja",
                            "インペイント対応 API の明示的な設定が必要。不足領域を生成してディスプレイに合わせます",
                        ),
                        (
                            "ko",
                            "인페인팅 지원 API 설정 필요. 대상 디스플레이에 맞게 부족한 영역을 생성합니다",
                        ),
                        (
                            "de",
                            "Erfordert eine explizit konfigurierte Inpainting-API; ergänzt fehlende Bildbereiche für das Ziel-Display",
                        ),
                        (
                            "fr",
                            "Nécessite une API d'inpainting configurée ; génère les zones manquantes pour l'écran cible",
                        ),
                        (
                            "es",
                            "Requiere una API de inpainting configurada; genera las regiones faltantes para la pantalla",
                        ),
                        (
                            "pt",
                            "Requer uma API de inpainting configurada; gera áreas ausentes para a tela de destino",
                        ),
                        (
                            "it",
                            "Richiede un'API di inpainting configurata; genera le aree mancanti per lo schermo",
                        ),
                        (
                            "ru",
                            "Требует настроенный API inpainting; дорисовывает недостающие области под экран",
                        ),
                        (
                            "ar",
                            "يتطلب واجهة برمجة إعادة رسم مُعدة صراحةً؛ يولّد المناطق المفقودة للشاشة المستهدفة",
                        ),
                    ]),
                },
                ImageProcessingOption {
                    id: "upscale-fill".into(),
                    label: localized([
                        ("en", "Enhance and fill"),
                        ("zh", "增强并填满"),
                        ("zh-Hant", "增強並填滿"),
                        ("ja", "高画質化して画面に合わせる"),
                        ("ko", "향상 후 채우기"),
                        ("de", "Verbessern und füllen"),
                        ("fr", "Améliorer et remplir"),
                        ("es", "Mejorar y rellenar"),
                        ("pt", "Aprimorar e preencher"),
                        ("it", "Migliora e riempi"),
                        ("ru", "Улучшить и заполнить"),
                        ("ar", "تحسين وملء الشاشة"),
                    ]),
                    description: localized([
                        (
                            "en",
                            "Use the selected spatial or neural backend, then crop to fill the display",
                        ),
                        ("zh", "使用选定的空间算法或神经模型增强，再裁剪铺满显示器"),
                        (
                            "zh-Hant",
                            "使用選定的空間演算法或神經模型增強，再裁切鋪滿顯示器",
                        ),
                        (
                            "ja",
                            "選択した空間アルゴリズムまたはニューラルモデルで高画質化し、画面いっぱいにトリミングします",
                        ),
                        (
                            "ko",
                            "선택한 공간 알고리즘 또는 신경망 모델로 향상한 뒤 화면을 채우도록 자릅니다",
                        ),
                        (
                            "de",
                            "Verbessert mit dem gewählten räumlichen oder neuronalen Backend und schneidet bildfüllend zu",
                        ),
                        (
                            "fr",
                            "Améliore avec le moteur spatial ou neuronal choisi, puis recadre pour remplir l'écran",
                        ),
                        (
                            "es",
                            "Mejora con el motor espacial o neuronal elegido y recorta para llenar la pantalla",
                        ),
                        (
                            "pt",
                            "Aprimora com o mecanismo espacial ou neural selecionado e recorta para preencher a tela",
                        ),
                        (
                            "it",
                            "Migliora con il motore spaziale o neurale scelto, poi ritaglia per riempire lo schermo",
                        ),
                        (
                            "ru",
                            "Улучшает выбранным пространственным или нейросетевым движком и обрезает под экран",
                        ),
                        (
                            "ar",
                            "يحسّن بالمحرك المكاني أو العصبي المختار ثم يقتص الصورة لملء الشاشة",
                        ),
                    ]),
                },
                ImageProcessingOption {
                    id: "upscale-blur".into(),
                    label: localized([
                        ("en", "Enhance with blurred backdrop"),
                        ("zh", "增强 + 虚化背景"),
                        ("zh-Hant", "增強 + 模糊背景"),
                        ("ja", "高画質化 + ぼかし背景"),
                        ("ko", "향상 + 흐린 배경"),
                        ("de", "Verbessern + unscharfer Hintergrund"),
                        ("fr", "Améliorer + arrière-plan flouté"),
                        ("es", "Mejorar + fondo desenfocado"),
                        ("pt", "Aprimorar + fundo desfocado"),
                        ("it", "Migliora + sfondo sfocato"),
                        ("ru", "Улучшение + размытый фон"),
                        ("ar", "تحسين + خلفية ضبابية"),
                    ]),
                    description: localized([
                        (
                            "en",
                            "Enhance with the selected spatial algorithm or neural model and retain the full foreground over a blurred backdrop",
                        ),
                        (
                            "zh",
                            "使用选定的空间算法或神经模型增强，在虚化背景上保留完整主体",
                        ),
                        (
                            "zh-Hant",
                            "使用選定的空間演算法或神經模型增強，在模糊背景上保留完整主體",
                        ),
                        (
                            "ja",
                            "選択したアルゴリズムまたはニューラルモデルで高画質化し、ぼかし背景の上に前景全体を表示します",
                        ),
                        (
                            "ko",
                            "선택한 알고리즘 또는 신경망 모델로 향상하고 흐린 배경 위에 전체 전경을 유지합니다",
                        ),
                        (
                            "de",
                            "Verbessert mit dem gewählten Algorithmus oder Modell und erhält das vollständige Motiv vor unscharfem Hintergrund",
                        ),
                        (
                            "fr",
                            "Améliore avec l'algorithme ou modèle choisi et conserve le sujet entier sur un fond flouté",
                        ),
                        (
                            "es",
                            "Mejora con el algoritmo o modelo elegido y conserva el primer plano completo sobre un fondo desenfocado",
                        ),
                        (
                            "pt",
                            "Aprimora com o algoritmo ou modelo selecionado e mantém o primeiro plano completo sobre fundo desfocado",
                        ),
                        (
                            "it",
                            "Migliora con l'algoritmo o modello scelto e mantiene il soggetto intero su sfondo sfocato",
                        ),
                        (
                            "ru",
                            "Улучшает выбранным алгоритмом или моделью, сохраняя весь передний план на размытом фоне",
                        ),
                        (
                            "ar",
                            "يحسّن بالخوارزمية أو النموذج المختار ويحتفظ بالمقدمة كاملة فوق خلفية ضبابية",
                        ),
                    ]),
                },
            ],
            enhancement: Some(ImageEnhancementDescription {
                modes: BTreeMap::from([
                    ("upscale-outpaint".into(), EnhancementMode::Outpaint),
                    ("upscale-fill".into(), EnhancementMode::Upscale),
                    ("upscale-blur".into(), EnhancementMode::Upscale),
                ]),
                resources,
                models: vec![
                    InferenceModel {
                        id: "realesrgan-x4plus".into(),
                        label: localized([
                            ("en", "Photographs · Real-ESRGAN x4plus"),
                            ("zh", "照片 · Real-ESRGAN x4plus"),
                            ("zh-Hant", "相片 · Real-ESRGAN x4plus"),
                            ("ja", "写真 · Real-ESRGAN x4plus"),
                            ("ko", "사진 · Real-ESRGAN x4plus"),
                            ("de", "Fotos · Real-ESRGAN x4plus"),
                            ("fr", "Photos · Real-ESRGAN x4plus"),
                            ("es", "Fotografías · Real-ESRGAN x4plus"),
                            ("pt", "Fotografias · Real-ESRGAN x4plus"),
                            ("it", "Fotografie · Real-ESRGAN x4plus"),
                            ("ru", "Фотографии · Real-ESRGAN x4plus"),
                            ("ar", "صور فوتوغرافية · Real-ESRGAN x4plus"),
                        ]),
                        scale: 4,
                    },
                    InferenceModel {
                        id: "realesrgan-x4plus-anime".into(),
                        label: localized([
                            ("en", "Illustrations · Real-ESRGAN x4plus anime"),
                            ("zh", "插画 · Real-ESRGAN x4plus anime"),
                            ("zh-Hant", "插畫 · Real-ESRGAN x4plus anime"),
                            ("ja", "イラスト · Real-ESRGAN x4plus anime"),
                            ("ko", "일러스트 · Real-ESRGAN x4plus anime"),
                            ("de", "Illustrationen · Real-ESRGAN x4plus anime"),
                            ("fr", "Illustrations · Real-ESRGAN x4plus anime"),
                            ("es", "Ilustraciones · Real-ESRGAN x4plus anime"),
                            ("pt", "Ilustrações · Real-ESRGAN x4plus anime"),
                            ("it", "Illustrazioni · Real-ESRGAN x4plus anime"),
                            ("ru", "Иллюстрации · Real-ESRGAN x4plus anime"),
                            ("ar", "رسوم توضيحية · Real-ESRGAN x4plus anime"),
                        ]),
                        scale: 4,
                    },
                ],
            }),
        })
    }
    fn plan_image(&self, r: &ImageProcessingRequest) -> Result<ImageRenderPlan, PluginError> {
        if [
            r.input_width,
            r.input_height,
            r.output_width,
            r.output_height,
        ]
        .contains(&0)
        {
            return Err(PluginError::InvalidConfig(
                "Positive image dimensions required".into(),
            ));
        }
        let (iw, ih, ow, oh) = (
            r.input_width,
            r.input_height,
            r.output_width,
            r.output_height,
        );
        let fit = (f64::from(ow) / f64::from(iw))
            .min(f64::from(oh) / f64::from(ih))
            .min(1.0);
        let (w, h) = (
            (f64::from(iw) * fit).round().max(1.0) as u32,
            (f64::from(ih) * fit).round().max(1.0) as u32,
        );
        let foreground = ImageLayer {
            source_x: 0,
            source_y: 0,
            source_width: iw,
            source_height: ih,
            width: w,
            height: h,
            x: ((ow - w) / 2) as i32,
            y: ((oh - h) / 2) as i32,
            blur_sigma: 0.0,
        };
        let cover_crop = || {
            let (cw, ch) = if u64::from(iw) * u64::from(oh) > u64::from(ih) * u64::from(ow) {
                (
                    ((u64::from(ih) * u64::from(ow) / u64::from(oh)).max(1)) as u32,
                    ih,
                )
            } else {
                (
                    iw,
                    ((u64::from(iw) * u64::from(oh) / u64::from(ow)).max(1)) as u32,
                )
            };
            ((iw - cw) / 2, (ih - ch) / 2, cw, ch)
        };
        let layers = match r.option.as_str() {
            "upscale-outpaint" if iw == ow && ih == oh => vec![foreground],
            "upscale-fill" => {
                let (sx, sy, cw, ch) = cover_crop();
                vec![ImageLayer {
                    source_x: sx,
                    source_y: sy,
                    source_width: cw,
                    source_height: ch,
                    width: ow,
                    height: oh,
                    x: 0,
                    y: 0,
                    blur_sigma: 0.0,
                }]
            }
            "upscale-blur" if w == ow && h == oh => vec![foreground],
            "upscale-blur" => {
                let (sx, sy, cw, ch) = cover_crop();
                vec![
                    ImageLayer {
                        source_x: sx,
                        source_y: sy,
                        source_width: cw,
                        source_height: ch,
                        width: ow,
                        height: oh,
                        x: 0,
                        y: 0,
                        blur_sigma: 24.0,
                    },
                    foreground,
                ]
            }
            _ => {
                return Err(PluginError::InvalidConfig(
                    "Unavailable mode or incomplete outpaint result".into(),
                ));
            }
        };
        Ok(ImageRenderPlan {
            background: [0, 0, 0, 255],
            layers,
        })
    }
}

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(SuperResolutionPlugin);

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_target_fill_and_outpaint_plans_match_contract() {
        let mut r: ImageProcessingRequest =
            serde_json::from_str(include_str!("../tests/fixtures/portrait.json")).unwrap();
        let plan = SuperResolutionPlugin.plan_image(&r).unwrap();
        assert_eq!((plan.layers[0].width, plan.layers[0].height), (1920, 1080));
        assert_eq!((plan.layers[1].width, plan.layers[1].height), (600, 900));

        r.option = "upscale-fill".into();
        let fill = SuperResolutionPlugin.plan_image(&r).unwrap();
        assert_eq!(fill.layers.len(), 1);
        assert_eq!((fill.layers[0].width, fill.layers[0].height), (1920, 1080));
        assert_eq!(fill.layers[0].blur_sigma, 0.0);

        r.option = "upscale-outpaint".into();
        assert!(SuperResolutionPlugin.plan_image(&r).is_err());
        r.input_width = 1920;
        r.input_height = 1080;
        assert_eq!(
            SuperResolutionPlugin.plan_image(&r).unwrap().layers.len(),
            1
        );
    }
}
