use std::collections::BTreeMap;
use wallpaper_plugin_sdk::{
    ConfigSchema, ConfigUiSchema, ImageLayer, ImageProcessingOption, ImageProcessingRequest,
    ImageProcessorDescription, ImageRenderPlan, Plugin, PluginError, PluginManifest,
    SourceCapabilities,
};

pub struct ImageFitPlugin;

fn localized(entries: [(&str, &str); 12]) -> BTreeMap<String, String> {
    entries
        .into_iter()
        .map(|(k, v)| (k.into(), v.into()))
        .collect()
}

impl Plugin for ImageFitPlugin {
    fn manifest(&self) -> PluginManifest {
        PluginManifest::new(
            "org.wallpaper.processor.image-fit",
            "Still Image Fit",
            env!("CARGO_PKG_VERSION"),
            "Still",
            "Offline image composition for any screen shape",
            Vec::<String>::new(),
        )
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
    fn validate_config(
        &self,
        _config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<(), PluginError> {
        Ok(())
    }
    fn image_processor(&self) -> Option<ImageProcessorDescription> {
        Some(ImageProcessorDescription {
            enhancement: None,
            options: vec![
                ImageProcessingOption {
                    id: "blur".into(),
                    label: localized([
                        ("en", "Blurred background"),
                        ("zh", "虚化背景"),
                        ("zh-Hant", "模糊背景"),
                        ("ja", "ぼかし背景"),
                        ("ko", "흐린 배경"),
                        ("de", "Unscharfer Hintergrund"),
                        ("fr", "Arrière-plan flouté"),
                        ("es", "Fondo desenfocado"),
                        ("pt", "Fundo desfocado"),
                        ("it", "Sfondo sfocato"),
                        ("ru", "Размытый фон"),
                        ("ar", "خلفية ضبابية"),
                    ]),
                    description: localized([
                        (
                            "en",
                            "Keep the full image clear without enlarging; blur only the space around it",
                        ),
                        (
                            "zh",
                            "完整前景保持清晰且不盲目放大，仅用同图虚化补足空余区域",
                        ),
                        (
                            "zh-Hant",
                            "完整前景保持清晰且不盲目放大，僅用同圖模糊補足空餘區域",
                        ),
                        (
                            "ja",
                            "画像を無理に拡大せず鮮明なまま表示し、余白のみぼかし背景で埋めます",
                        ),
                        (
                            "ko",
                            "원본을 무리하게 확대하지 않고 선명하게 유지하며 여백만 흐리게 채웁니다",
                        ),
                        (
                            "de",
                            "Hält das gesamte Bild scharf ohne Vergrößerung und füllt den Randbereich unscharf",
                        ),
                        (
                            "fr",
                            "Garde l'image entière nette sans l'agrandir et floute uniquement les marges",
                        ),
                        (
                            "es",
                            "Mantiene toda la imagen nítida sin ampliarla y desenfoca solo el espacio sobrante",
                        ),
                        (
                            "pt",
                            "Mantém a imagem inteira nítida sem ampliar e desfoca apenas o espaço restante",
                        ),
                        (
                            "it",
                            "Mantiene l'intera immagine nitida senza ingrandirla e sfoca solo i margini",
                        ),
                        (
                            "ru",
                            "Сохраняет изображение чётким без увеличения, размывая только пустые поля",
                        ),
                        (
                            "ar",
                            "يحافظ على وضوح الصورة كاملة دون تكبير ويموّه المساحة المحيطة بها فقط",
                        ),
                    ]),
                },
                ImageProcessingOption {
                    id: "fill".into(),
                    label: localized([
                        ("en", "Fill screen"),
                        ("zh", "填满屏幕"),
                        ("zh-Hant", "填滿螢幕"),
                        ("ja", "画面いっぱいに表示"),
                        ("ko", "화면 채우기"),
                        ("de", "Bildschirm füllen"),
                        ("fr", "Remplir l'écran"),
                        ("es", "Rellenar pantalla"),
                        ("pt", "Preencher tela"),
                        ("it", "Riempi schermo"),
                        ("ru", "Заполнить экран"),
                        ("ar", "ملء الشاشة"),
                    ]),
                    description: localized([
                        ("en", "Enlarge proportionally and crop the edges"),
                        ("zh", "等比放大，裁去超出屏幕的部分"),
                        ("zh-Hant", "等比例放大，裁去超出螢幕的部分"),
                        ("ja", "縦横比を保って拡大し、はみ出す端をトリミングします"),
                        (
                            "ko",
                            "비율을 유지해 확대하고 화면을 벗어나는 가장자리를 자릅니다",
                        ),
                        ("de", "Proportional vergrößern und Ränder zuschneiden"),
                        ("fr", "Agrandir proportionnellement et recadrer les bords"),
                        ("es", "Ampliar proporcionalmente y recortar los bordes"),
                        ("pt", "Ampliar proporcionalmente e cortar as bordas"),
                        ("it", "Ingrandisci proporzionalmente e ritaglia i bordi"),
                        ("ru", "Пропорционально увеличить и обрезать края"),
                        ("ar", "تكبير متناسب واقتصاص الحواف الزائدة"),
                    ]),
                },
                ImageProcessingOption {
                    id: "fit".into(),
                    label: localized([
                        ("en", "Show whole image"),
                        ("zh", "完整显示"),
                        ("zh-Hant", "完整顯示"),
                        ("ja", "全体を表示"),
                        ("ko", "전체 이미지 표시"),
                        ("de", "Ganzes Bild zeigen"),
                        ("fr", "Afficher l'image entière"),
                        ("es", "Mostrar imagen completa"),
                        ("pt", "Mostrar imagem inteira"),
                        ("it", "Mostra immagine intera"),
                        ("ru", "Показать целиком"),
                        ("ar", "عرض الصورة كاملة"),
                    ]),
                    description: localized([
                        ("en", "Keep every edge; leave space where needed"),
                        ("zh", "保留完整画面，空余区域留黑"),
                        ("zh-Hant", "保留完整畫面，空餘區域留黑"),
                        ("ja", "四辺すべてを収め、必要に応じて余白を残します"),
                        ("ko", "모든 가장자리를 유지하고 필요한 곳에 여백을 둡니다"),
                        ("de", "Alle Ränder behalten und bei Bedarf Rand lassen"),
                        (
                            "fr",
                            "Conserver tous les bords en laissant des marges si nécessaire",
                        ),
                        (
                            "es",
                            "Conservar todos los bordes dejando margen cuando sea necesario",
                        ),
                        (
                            "pt",
                            "Manter todas as bordas deixando margem quando necessário",
                        ),
                        (
                            "it",
                            "Mantieni tutti i bordi lasciando spazio dove necessario",
                        ),
                        ("ru", "Сохранить все края, оставляя поля при необходимости"),
                        ("ar", "الاحتفاظ بجميع الحواف وترك مساحة فارغة عند الحاجة"),
                    ]),
                },
                ImageProcessingOption {
                    id: "stretch".into(),
                    label: localized([
                        ("en", "Stretch"),
                        ("zh", "拉伸"),
                        ("zh-Hant", "延展"),
                        ("ja", "引き伸ばし"),
                        ("ko", "늘리기"),
                        ("de", "Strecken"),
                        ("fr", "Étirer"),
                        ("es", "Estirar"),
                        ("pt", "Esticar"),
                        ("it", "Adatta (allunga)"),
                        ("ru", "Растянуть"),
                        ("ar", "تمديد"),
                    ]),
                    description: localized([
                        ("en", "Fill the screen by changing the proportions"),
                        ("zh", "拉伸至屏幕大小，画面比例会改变"),
                        ("zh-Hant", "延展至螢幕大小，畫面比例會改變"),
                        ("ja", "縦横比を変更して画面いっぱいに合わせます"),
                        ("ko", "비율을 변경하여 화면을 가득 채웁니다"),
                        ("de", "Füllt den Bildschirm durch Änderung der Proportionen"),
                        ("fr", "Remplit l'écran en modifiant les proportions"),
                        ("es", "Rellena la pantalla cambiando las proporciones"),
                        ("pt", "Preenche a tela alterando as proporções"),
                        ("it", "Riempie lo schermo modificando le proporzioni"),
                        ("ru", "Заполняет экран с изменением пропорций"),
                        ("ar", "ملء الشاشة مع تغيير الأبعاد والنسب"),
                    ]),
                },
                ImageProcessingOption {
                    id: "original".into(),
                    label: localized([
                        ("en", "Original size"),
                        ("zh", "原尺寸"),
                        ("zh-Hant", "原始尺寸"),
                        ("ja", "元のサイズ"),
                        ("ko", "원본 크기"),
                        ("de", "Originalgröße"),
                        ("fr", "Taille originale"),
                        ("es", "Tamaño original"),
                        ("pt", "Tamanho original"),
                        ("it", "Dimensione originale"),
                        ("ru", "Исходный размер"),
                        ("ar", "الحجم الأصلي"),
                    ]),
                    description: localized([
                        ("en", "Keep the original pixels, centered on screen"),
                        ("zh", "不缩放，居中显示，超出屏幕的部分裁去"),
                        ("zh-Hant", "不縮放，置中顯示，超出螢幕的部分裁去"),
                        ("ja", "元の解像度のまま中央に配置します"),
                        ("ko", "크기를 바꾸지 않고 화면 중앙에 배치합니다"),
                        (
                            "de",
                            "Behält die Originalpixel bei und zentriert auf dem Bildschirm",
                        ),
                        ("fr", "Conserve les pixels d'origine, centrés à l'écran"),
                        (
                            "es",
                            "Conserva los píxeles originales centrados en la pantalla",
                        ),
                        ("pt", "Mantém os pixels originais centralizados na tela"),
                        ("it", "Mantiene i pixel originali centrati sullo schermo"),
                        ("ru", "Сохраняет исходные пиксели по центру экрана"),
                        ("ar", "الاحتفاظ بالبكسل الأصلي في منتصف الشاشة"),
                    ]),
                },
            ],
        })
    }
    fn plan_image(&self, request: &ImageProcessingRequest) -> Result<ImageRenderPlan, PluginError> {
        let r = request;
        if [
            r.input_width,
            r.input_height,
            r.output_width,
            r.output_height,
        ]
        .contains(&0)
        {
            return Err(PluginError::InvalidConfig(
                "image and screen dimensions must be positive".into(),
            ));
        }
        let iw = r.input_width;
        let ih = r.input_height;
        let ow = r.output_width;
        let oh = r.output_height;
        let centered =
            |width: u32, height: u32, sx: u32, sy: u32, sw: u32, sh: u32, blur_sigma: f32| {
                ImageLayer {
                    source_x: sx,
                    source_y: sy,
                    source_width: sw,
                    source_height: sh,
                    width,
                    height,
                    x: ((i64::from(ow) - i64::from(width)) / 2) as i32,
                    y: ((i64::from(oh) - i64::from(height)) / 2) as i32,
                    blur_sigma,
                }
            };
        let fill = |blur| {
            let (cw, ch) = if u64::from(iw) * u64::from(oh) > u64::from(ih) * u64::from(ow) {
                (
                    ((u64::from(ih) * u64::from(ow)) / u64::from(oh)).max(1) as u32,
                    ih,
                )
            } else {
                (
                    iw,
                    ((u64::from(iw) * u64::from(oh)) / u64::from(ow)).max(1) as u32,
                )
            };
            centered(ow, oh, (iw - cw) / 2, (ih - ch) / 2, cw, ch, blur)
        };
        let fit = |allow_enlargement: bool| {
            let scale = (f64::from(ow) / f64::from(iw)).min(f64::from(oh) / f64::from(ih));
            let scale = if allow_enlargement {
                scale
            } else {
                scale.min(1.0)
            };
            centered(
                (f64::from(iw) * scale).round().max(1.0) as u32,
                (f64::from(ih) * scale).round().max(1.0) as u32,
                0,
                0,
                iw,
                ih,
                0.0,
            )
        };
        let layers = match r.option.as_str() {
            "fill" => vec![fill(0.0)],
            "fit" => vec![fit(true)],
            "stretch" => vec![centered(ow, oh, 0, 0, iw, ih, 0.0)],
            "original" => {
                let w = iw.min(ow);
                let h = ih.min(oh);
                vec![centered(w, h, (iw - w) / 2, (ih - h) / 2, w, h, 0.0)]
            }
            "blur" => {
                let foreground = fit(false);
                // The sandbox has geometry, not pixels. The renderer skips
                // this backdrop only after proving a covering foreground is
                // opaque; alpha images still need the layer below them.
                vec![fill(24.0), foreground]
            }
            _ => {
                return Err(PluginError::InvalidConfig(
                    "unknown image fit option".into(),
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
wallpaper_plugin_sdk::export_source_plugin!(ImageFitPlugin);

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn first_choice_uses_a_blurred_backdrop_and_keeps_the_foreground_clear() {
        let description = ImageFitPlugin.image_processor().unwrap();
        let mut request: ImageProcessingRequest =
            serde_json::from_str(include_str!("../tests/fixtures/portrait.json")).unwrap();
        request.option = description.options[0].id.clone();
        let plan = ImageFitPlugin.plan_image(&request).unwrap();
        assert_eq!(plan.layers.len(), 2);
        assert!(plan.layers[0].blur_sigma > 0.0);
        assert_eq!(plan.layers[1].blur_sigma, 0.0);
        assert_eq!(plan.layers[1].source_width, request.input_width);
        assert_eq!(plan.layers[1].source_height, request.input_height);
    }
    #[test]
    fn portrait_modes_preserve_geometry_and_background_layers() {
        let mut r: ImageProcessingRequest =
            serde_json::from_str(include_str!("../tests/fixtures/portrait.json")).unwrap();
        let plan = ImageFitPlugin.plan_image(&r).unwrap();
        assert_eq!(plan.layers.len(), 2);
        assert_eq!((plan.layers[0].width, plan.layers[0].height), (1920, 1080));
        assert!(plan.layers[0].blur_sigma > 0.0);
        assert_eq!((plan.layers[1].width, plan.layers[1].height), (600, 900));
        r.option = "fit".into();
        let layer = ImageFitPlugin.plan_image(&r).unwrap().layers.remove(0);
        assert_eq!((layer.width, layer.height), (720, 1080));
        r.option = "original".into();
        let layer = ImageFitPlugin.plan_image(&r).unwrap().layers.remove(0);
        assert_eq!(
            (layer.width, layer.height, layer.x, layer.y),
            (600, 900, 660, 90)
        );
        r.option = "stretch".into();
        let layer = ImageFitPlugin.plan_image(&r).unwrap().layers.remove(0);
        assert_eq!(
            (
                layer.width,
                layer.height,
                layer.source_width,
                layer.source_height
            ),
            (1920, 1080, 600, 900)
        );
        r.option = "unknown".into();
        assert!(ImageFitPlugin.plan_image(&r).is_err());
        r.output_height = 0;
        assert!(ImageFitPlugin.plan_image(&r).is_err());
    }
    #[test]
    fn blur_uses_each_physical_target_and_retains_alpha_safe_layer_plans() {
        let mut request = ImageProcessingRequest {
            option: "blur".into(),
            input_width: 1920,
            input_height: 1080,
            output_width: 1920,
            output_height: 1080,
        };
        let native = ImageFitPlugin.plan_image(&request).unwrap();
        assert_eq!(native.layers.len(), 2);
        assert_eq!(
            (
                native.layers[1].width,
                native.layers[1].height,
                native.layers[1].blur_sigma
            ),
            (1920, 1080, 0.0)
        );
        request.output_width = 3840;
        request.output_height = 2160;
        let external = ImageFitPlugin.plan_image(&request).unwrap();
        assert_eq!(external.layers.len(), 2);
        assert_eq!(
            (
                external.layers[1].width,
                external.layers[1].height,
                external.layers[1].x,
                external.layers[1].y
            ),
            (1920, 1080, 960, 540)
        );
        assert!(external.layers[0].blur_sigma > 0.0);
        request.output_width = 960;
        request.output_height = 540;
        let smaller = ImageFitPlugin.plan_image(&request).unwrap();
        assert_eq!(smaller.layers.len(), 2);
        assert_eq!(
            (smaller.layers[1].width, smaller.layers[1].height),
            (960, 540)
        );
    }
    #[test]
    fn blur_keeps_the_whole_foreground_on_portrait_and_ultrawide_targets() {
        for (width, height, foreground_width, foreground_height, x, y) in [
            (1080, 1920, 1080, 608, 0, 656),
            (3440, 1440, 1920, 1080, 760, 180),
        ] {
            let request = ImageProcessingRequest {
                option: "blur".into(),
                input_width: 1920,
                input_height: 1080,
                output_width: width,
                output_height: height,
            };
            let plan = ImageFitPlugin.plan_image(&request).unwrap();
            assert_eq!(plan.layers.len(), 2);
            let foreground = &plan.layers[1];
            assert_eq!(
                (
                    foreground.width,
                    foreground.height,
                    foreground.x,
                    foreground.y
                ),
                (foreground_width, foreground_height, x, y)
            );
            assert_eq!(
                (
                    foreground.source_x,
                    foreground.source_y,
                    foreground.source_width,
                    foreground.source_height,
                    foreground.blur_sigma
                ),
                (0, 0, 1920, 1080, 0.0)
            );
        }
    }
}
