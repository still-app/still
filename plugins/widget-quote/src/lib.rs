mod quotes;

use std::collections::BTreeMap;

use serde_json::Value;
use wallpaper_plugin_sdk::*;

use crate::quotes::{Collection, build_pool, pick_quote};

const DEFAULT_INTERVAL_MINUTES: f64 = 60.0;
const MIN_INTERVAL_SECONDS: u32 = 60;
const MAX_INTERVAL_SECONDS: u32 = 86_400;
const MAX_CUSTOM_QUOTES_BYTES: usize = 32 * 1024;

pub struct WidgetQuotePlugin;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Cadence {
    Manual,
    Hourly,
    Daily,
    CustomMinutes,
}

#[derive(Debug, Clone)]
struct QuoteConfig {
    collection: Collection,
    custom_quotes: String,
    cadence: Cadence,
    interval_minutes: u32,
    show_attribution: bool,
}

fn invalid(msg: impl Into<String>) -> PluginError {
    PluginError::InvalidConfig(msg.into())
}

impl QuoteConfig {
    fn parse(config: &BTreeMap<String, Value>) -> Result<Self, PluginError> {
        let collection = match opt_str(config, "collection")? {
            None | Some("curated") => Collection::Curated,
            Some("custom") => Collection::Custom,
            Some("both") => Collection::Both,
            Some("story") => Collection::Story,
            Some("feed") => Collection::Feed,
            Some("imported") => Collection::Imported,
            Some("all") => Collection::All,
            Some(other) => return Err(invalid(format!("unknown collection: {other}"))),
        };
        let custom_quotes = opt_str(config, "custom_quotes")?.unwrap_or("").to_string();
        if custom_quotes.len() > MAX_CUSTOM_QUOTES_BYTES {
            return Err(invalid("custom_quotes exceeds 32 KiB"));
        }
        let cadence = match opt_str(config, "cadence")? {
            None | Some("hourly") => Cadence::Hourly,
            Some("manual") => Cadence::Manual,
            Some("daily") => Cadence::Daily,
            Some("custom_minutes") => Cadence::CustomMinutes,
            Some(other) => return Err(invalid(format!("unknown cadence: {other}"))),
        };
        let interval_minutes = parse_interval_minutes(config)?;
        let show_attribution = match config.get("show_attribution") {
            None | Some(Value::Null) => true,
            Some(Value::Bool(value)) => *value,
            Some(_) => return Err(invalid("show_attribution must be a boolean")),
        };
        Ok(Self {
            collection,
            custom_quotes,
            cadence,
            interval_minutes,
            show_attribution,
        })
    }

    fn refresh_seconds(&self) -> Option<u32> {
        match self.cadence {
            Cadence::Manual => None,
            Cadence::Hourly => Some(3600),
            Cadence::Daily => Some(MAX_INTERVAL_SECONDS),
            Cadence::CustomMinutes => Some(
                self.interval_minutes
                    .saturating_mul(60)
                    .clamp(MIN_INTERVAL_SECONDS, MAX_INTERVAL_SECONDS),
            ),
        }
    }
}

fn parse_interval_minutes(config: &BTreeMap<String, Value>) -> Result<u32, PluginError> {
    let Some(value) = config.get("interval_minutes").filter(|v| !v.is_null()) else {
        return Ok(DEFAULT_INTERVAL_MINUTES as u32);
    };
    let minutes = value
        .as_f64()
        .ok_or_else(|| invalid("interval_minutes must be a number"))?;
    if !minutes.is_finite() || !(1.0..=1440.0).contains(&minutes) {
        return Err(invalid("interval_minutes must be between 1 and 1440"));
    }
    Ok(minutes.round() as u32)
}

fn opt_str<'a>(
    config: &'a BTreeMap<String, Value>,
    key: &str,
) -> Result<Option<&'a str>, PluginError> {
    match config.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(value)) => Ok(Some(value.as_str())),
        Some(_) => Err(invalid(format!("{key} must be a string"))),
    }
}

fn field(key: &str, label: &str, description: &str, kind: ConfigFieldKind) -> ConfigField {
    ConfigField {
        key: key.into(),
        label: label.into(),
        description: Some(description.into()),
        required: false,
        sensitive: false,
        kind,
    }
}

fn select_field(
    key: &str,
    label: &str,
    description: &str,
    options: &[(&str, &str)],
) -> ConfigField {
    let options = options
        .iter()
        .map(|(value, label)| SelectOption {
            value: (*value).into(),
            label: (*label).into(),
        })
        .collect();
    field(key, label, description, ConfigFieldKind::Select { options })
}

fn content_inputs() -> Vec<WidgetTextInputDefinition> {
    [
        ("feeds", "Subscriptions", "订阅来源", "feed", true, false),
        (
            "imports",
            "Imported collections",
            "导入语录集",
            "imported",
            false,
            true,
        ),
    ]
    .into_iter()
    .map(
        |(key, en, zh, collection, allow_remote, allow_import)| WidgetTextInputDefinition {
            key: key.into(),
            label: [
                ("en", en),
                ("zh", zh),
                (
                    "zh-Hant",
                    if allow_remote {
                        "訂閱來源"
                    } else {
                        "匯入語錄集"
                    },
                ),
                (
                    "ja",
                    if allow_remote {
                        "購読先"
                    } else {
                        "読み込んだ引用集"
                    },
                ),
                (
                    "ko",
                    if allow_remote {
                        "구독 소스"
                    } else {
                        "가져온 모음"
                    },
                ),
                (
                    "de",
                    if allow_remote {
                        "Abonnierte Quellen"
                    } else {
                        "Importierte Sammlungen"
                    },
                ),
                (
                    "fr",
                    if allow_remote {
                        "Sources abonnées"
                    } else {
                        "Collections importées"
                    },
                ),
                (
                    "es",
                    if allow_remote {
                        "Fuentes suscritas"
                    } else {
                        "Colecciones importadas"
                    },
                ),
                (
                    "pt",
                    if allow_remote {
                        "Fontes assinadas"
                    } else {
                        "Coleções importadas"
                    },
                ),
                (
                    "it",
                    if allow_remote {
                        "Fonti sottoscritte"
                    } else {
                        "Raccolte importate"
                    },
                ),
                (
                    "ru",
                    if allow_remote {
                        "Источники подписок"
                    } else {
                        "Импортированные подборки"
                    },
                ),
                (
                    "ar",
                    if allow_remote {
                        "مصادر الاشتراكات"
                    } else {
                        "المجموعات المستوردة"
                    },
                ),
            ]
            .into_iter()
            .map(|(locale, label)| (locale.into(), label.into()))
            .collect(),
            formats: ["rss", "atom", "json", "text"]
                .into_iter()
                .map(str::to_owned)
                .collect(),
            allow_remote,
            allow_import,
            max_bytes: 256 * 1024,
            max_entries: 128,
            active_when: Some(WidgetTextInputCondition {
                config_key: "collection".into(),
                values: vec![collection.into(), "all".into()],
            }),
        },
    )
    .collect()
}

fn content_pool(
    cfg: &QuoteConfig,
    request: &WidgetContentRequest,
) -> Result<Vec<quotes::QuoteEntry>, PluginError> {
    let mut pool = build_pool(cfg.collection, &cfg.custom_quotes);
    for (enabled, key) in [
        (
            matches!(cfg.collection, Collection::Feed | Collection::All),
            "feeds",
        ),
        (
            matches!(cfg.collection, Collection::Imported | Collection::All),
            "imports",
        ),
    ] {
        if !enabled {
            continue;
        }
        if let Some(entries) = request.inputs.get(key) {
            if entries.len() > 128 {
                return Err(invalid(format!("{key} exceeds 128 normalized entries")));
            }
            for entry in entries {
                if entry.text.trim().is_empty() || entry.text.len() > 8 * 1024 {
                    return Err(invalid(format!("{key} includes empty or oversized text")));
                }
                if [entry.author.as_deref(), entry.source.as_deref()]
                    .into_iter()
                    .flatten()
                    .any(|v| v.len() > 1024)
                    || entry.source_url.as_ref().is_some_and(|v| v.len() > 4096)
                {
                    return Err(invalid(format!("{key} includes oversized attribution")));
                }
                pool.push(quotes::QuoteEntry {
                    text: entry.text.trim().into(),
                    author: entry.author.clone(),
                    source: entry.source.clone(),
                    source_url: entry.source_url.clone(),
                });
            }
        }
    }
    if matches!(cfg.collection, Collection::Story | Collection::All)
        && let Some(wallpaper) = request.wallpaper.as_ref()
    {
        let text = if wallpaper.translation_active {
            wallpaper
                .story_translated
                .as_deref()
                .filter(|s| !s.trim().is_empty())
                .unwrap_or(&wallpaper.story_body)
        } else {
            &wallpaper.story_body
        };
        if !text.trim().is_empty() {
            let author =
                (!wallpaper.author.trim().is_empty()).then(|| wallpaper.author.trim().to_owned());
            let mut source = Vec::new();
            let credit = wallpaper.credit.trim();
            if !credit.is_empty() && author.as_deref() != Some(credit) {
                source.push(credit);
            }
            let name = wallpaper.source_name.trim();
            if !name.is_empty()
                && !source
                    .iter()
                    .any(|v| v.to_lowercase().contains(&name.to_lowercase()))
            {
                source.push(name);
            }
            pool.push(quotes::QuoteEntry {
                text: text.trim().into(),
                author,
                source: (!source.is_empty()).then(|| source.join(" · ")),
                source_url: wallpaper.source_page_url.clone(),
            });
        }
    }
    // The same text can be delivered by multiple subscribed/imported documents.
    // Keep attribution-distinct entries; identical entries occupy a single turn.
    let mut seen = std::collections::BTreeSet::new();
    pool.retain(|entry| {
        seen.insert((
            entry.text.clone(),
            entry.author.clone(),
            entry.source.clone(),
            entry.source_url.clone(),
        ))
    });
    Ok(pool)
}

impl Plugin for WidgetQuotePlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.widget.widget-quote",
            "Daily Quote Widget",
            env!("CARGO_PKG_VERSION"),
            "Still",
            "Read picture stories, subscribed text sources, imported collections or curated and custom quotes.",
            std::iter::empty::<String>(),
        );
        manifest.api_version = WIDGET_TEXT_INPUT_API_VERSION.into();
        manifest
    }

    fn widget(&self) -> Option<WidgetDescription> {
        Some(WidgetDescription {
            default_title: BTreeMap::from([
                ("en".into(), "Daily Quote".into()),
                ("zh".into(), "每日一言".into()),
            ]),
            supported_surfaces: vec![WidgetSurface::InApp, WidgetSurface::Desktop],
            supported_bindings: vec![
                WidgetBindingKind::None,
                WidgetBindingKind::CurrentWallpaper,
                WidgetBindingKind::SelectedWallpaper,
            ],
            update_policy: WidgetUpdatePolicy::Interval {
                min_seconds: MIN_INTERVAL_SECONDS,
                default_seconds: 3600,
            },
            default_size: WidgetSize {
                width: 400,
                height: 184,
            },
            supports_manual_refresh: true,
            max_blocks: 4,
            text_inputs: content_inputs(),
        })
    }

    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities::default()
    }

    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 1,
            fields: vec![
                select_field(
                    "collection",
                    "Content collection",
                    "Read a picture story, subscribed text sources, imported collections, or bundled and custom quotes.",
                    &[
                        ("curated", "Curated public domain"),
                        ("custom", "Custom quotes only"),
                        ("both", "Curated and custom"),
                        ("story", "Picture story"),
                        ("feed", "Subscribed sources"),
                        ("imported", "Imported collections"),
                        ("all", "All available content"),
                    ],
                ),
                field(
                    "custom_quotes",
                    "Custom quotes",
                    "One quote per line using the format: Quote — Author | Source",
                    ConfigFieldKind::Text { default: None },
                ),
                select_field(
                    "cadence",
                    "Refresh cadence",
                    "How often the displayed content changes automatically.",
                    &[
                        ("hourly", "Hourly"),
                        ("manual", "Manual only"),
                        ("daily", "Daily"),
                        ("custom_minutes", "Custom minutes"),
                    ],
                ),
                field(
                    "interval_minutes",
                    "Interval (minutes)",
                    "Refresh interval in minutes (1 to 1440) for custom cadence.",
                    ConfigFieldKind::Number {
                        default: Some(DEFAULT_INTERVAL_MINUTES),
                    },
                ),
                field(
                    "show_attribution",
                    "Show attribution",
                    "Display the author and source when available.",
                    ConfigFieldKind::Toggle { default: true },
                ),
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: self
                .config_schema()
                .fields
                .into_iter()
                .map(|field| CardConfigItem::new(field.key, CardFieldWidth::Full))
                .collect(),
        }
    }

    fn validate_config(&self, config: &BTreeMap<String, Value>) -> Result<(), PluginError> {
        QuoteConfig::parse(config).map(|_| ())
    }

    fn render_widget(
        &self,
        request: &WidgetContentRequest,
    ) -> Result<WidgetContentResult, PluginError> {
        let cfg = QuoteConfig::parse(&request.config)?;
        let pool = content_pool(&cfg, request)?;
        if pool.is_empty() {
            let zh = request.locale.trim().to_ascii_lowercase().starts_with("zh");
            let (title, detail) = if cfg.collection == Collection::Story {
                if zh {
                    (
                        "暂无图片故事",
                        "请绑定当前或选中的壁纸；有真实故事说明时将在这里显示。",
                    )
                } else {
                    (
                        "No picture story available",
                        "Bind the current or selected wallpaper to read its story when provided.",
                    )
                }
            } else if matches!(cfg.collection, Collection::Feed | Collection::Imported) {
                if zh {
                    ("尚未加载内容", "在组件内容来源中添加订阅，或导入语录文件。")
                } else {
                    (
                        "No content loaded",
                        "Add a subscription or import a quotation document in this widget's content sources.",
                    )
                }
            } else if zh {
                (
                    "尚未添加自定义语录",
                    "请在组件设置中添加语录，每行一条（格式：语录 — 作者 | 出处）。",
                )
            } else {
                (
                    "No custom quotes configured",
                    "Add one quote per line in settings using: Quote — Author | Source.",
                )
            };
            return Ok(WidgetContentResult {
                blocks: Vec::new(),
                empty_state: Some(WidgetEmptyState {
                    title: title.into(),
                    detail: Some(detail.into()),
                }),
                next_refresh_seconds: if cfg.collection == Collection::Feed {
                    cfg.refresh_seconds()
                } else {
                    None
                },
            });
        }

        let next_refresh_seconds = cfg.refresh_seconds();
        let now = u64::try_from(request.now_unix_seconds.max(0)).unwrap_or(0);
        let bucket = next_refresh_seconds.map_or(0, |secs| now / u64::from(secs));
        let entry = pick_quote(&pool, &request.instance_id, bucket, request.refresh_nonce);

        let attribution = if cfg.show_attribution {
            entry.author.clone()
        } else {
            None
        };
        let mut blocks = vec![WidgetBlock::Quote {
            text: entry.text.clone(),
            attribution,
        }];
        if cfg.show_attribution
            && let Some(source) = &entry.source
        {
            blocks.push(WidgetBlock::Caption {
                text: source.clone(),
            });
        }

        Ok(WidgetContentResult {
            blocks,
            empty_state: None,
            next_refresh_seconds,
        })
    }
}

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(WidgetQuotePlugin);

#[cfg(test)]
mod tests;
