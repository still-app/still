use super::*;
use crate::{ConfigField, ConfigFieldKind};

fn schema() -> ConfigSchema {
    ConfigSchema {
        version: 1,
        fields: vec![
            ConfigField {
                key: "extra".into(),
                label: "Extra".into(),
                description: None,
                required: false,
                sensitive: false,
                kind: ConfigFieldKind::Toggle { default: false },
            },
            ConfigField {
                key: "value".into(),
                label: "Value".into(),
                description: None,
                required: true,
                sensitive: false,
                kind: ConfigFieldKind::Text { default: None },
            },
            ConfigField {
                key: "key".into(),
                label: "Key".into(),
                description: None,
                required: false,
                sensitive: true,
                kind: ConfigFieldKind::SecretReference,
            },
        ],
    }
}

fn extension() -> UiExtension {
    serde_json::from_value(serde_json::json!({"pages":[{"id":"settings","title":{"en":"Settings"},"placement":"settings","body":{"type":"column","children":[{"type":"switch","key":"extra"},{"type":"field","key":"value","visible_when":{"type":"equals","field":"extra","value":true}},{"type":"field","key":"key","visible_when":{"type":"equals","field":"extra","value":true},"required_when":{"type":"equals","field":"extra","value":true}}]}}]})).unwrap()
}

#[test]
fn hidden_required_branch_keeps_values_but_does_not_block_enable() {
    let ui = extension();
    ui.validate(&schema()).unwrap();
    let mut values = BTreeMap::from([("extra".into(), Value::Bool(false))]);
    assert!(validate_ui_config(&ui, &schema(), &values, true).is_ok());
    values.insert("extra".into(), Value::Bool(true));
    assert!(validate_ui_config(&ui, &schema(), &values, true).is_err());
    values.insert("value".into(), Value::String("retained".into()));
    values.insert("key".into(), Value::String("opaque".into()));
    assert!(validate_ui_config(&ui, &schema(), &values, true).is_ok());
    values.insert("extra".into(), Value::Bool(false));
    assert_eq!(values["value"], "retained");
}

#[test]
fn extension_rejects_unknown_fields_icons_actions_and_unsafe_links() {
    let mut ui = extension();
    ui.pages[0].region = Some(UiRegion::History);
    assert!(ui.validate(&schema()).is_err());
    ui.pages[0].placement = UiPlacement::Region;
    ui.validate(&schema()).unwrap();
    ui.pages[0].order = 1001;
    assert!(ui.validate(&schema()).is_err());
    ui.pages[0].order = 0;
    ui.pages[0].region = None;
    assert!(ui.validate(&schema()).is_err());
    ui = extension();
    ui.pages[0].body.kind = UiNodeKind::HelpLink {
        label: BTreeMap::from([("en".into(), "Help".into())]),
        url: url::Url::parse("file:///secret").unwrap(),
    };
    assert!(ui.validate(&schema()).is_err());
    assert!(
        serde_json::from_value::<UiNode>(serde_json::json!({"type":"icon","icon":"shell"}))
            .is_err()
    );
    ui.pages[0].body.kind = UiNodeKind::Button {
        label: BTreeMap::from([("en".into(), "Run".into())]),
        intent: UiIntent::Invoke {
            action_id: "not-declared".into(),
        },
        primary: false,
    };
    assert!(ui.validate(&schema()).is_err());
}

#[test]
fn credentials_may_be_tested_for_presence_but_never_compared_or_printed() {
    let mut ui = extension();
    ui.pages[0].body.visible_when = Some(UiCondition::Equals {
        field: "key".into(),
        value: Value::String("guess".into()),
    });
    assert!(ui.validate(&schema()).is_err());
    ui.pages[0].body.visible_when = Some(UiCondition::HasValue {
        field: "key".into(),
    });
    assert!(ui.validate(&schema()).is_ok());
}

#[test]
fn numeric_conditions_match_flutter_when_json_uses_integer_or_float_notation() {
    let rule = UiCondition::Equals {
        field: "count".into(),
        value: serde_json::json!(1.0),
    };
    assert!(rule.evaluate(&BTreeMap::from([("count".into(), serde_json::json!(1))])));
}
