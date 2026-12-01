use std::collections::HashSet;

use rand::seq::SliceRandom;
use rand::{Rng, SeedableRng, rngs::StdRng};
use uuid::Uuid;

use crate::{Asset, RotationRule, SelectionMode};

pub fn resolve_rule<'a>(rules: &'a [RotationRule], display_id: &str) -> Option<&'a RotationRule> {
    rules
        .iter()
        .filter(|rule| {
            rule.enabled
                && rule.deleted_at.is_none()
                && (rule.target_display_ids.is_empty()
                    || rule
                        .target_display_ids
                        .iter()
                        .any(|target| target == display_id))
        })
        .max_by(|left, right| {
            left.priority
                .cmp(&right.priority)
                .then_with(|| left.updated_at.cmp(&right.updated_at))
                .then_with(|| left.id.cmp(&right.id))
        })
}

/// `recent_asset_ids` is ordered from the most recent application to the oldest.
/// If the exclusion window covers every available image, relax it only enough
/// to allow the least recently used image(s). A one-image collection remains
/// usable; the configured window and library contents are never changed.
pub fn choose_candidate<'a>(
    rule: &RotationRule,
    assets: &'a [Asset],
    recent_asset_ids: &[Uuid],
    seed: u64,
) -> Option<&'a Asset> {
    let recent: HashSet<_> = recent_asset_ids
        .iter()
        .take(rule.avoid_recent_count)
        .copied()
        .collect();
    let mut candidates: Vec<_> = assets
        .iter()
        .filter(|asset| asset.is_available() && !recent.contains(&asset.id))
        .collect();

    if candidates.is_empty() {
        let available: Vec<_> = assets.iter().filter(|asset| asset.is_available()).collect();
        let last_use = |asset: &&Asset| recent_asset_ids.iter().position(|id| *id == asset.id);
        let oldest = available.iter().filter_map(last_use).max();
        candidates = available
            .into_iter()
            .filter(|asset| recent_asset_ids.iter().position(|id| *id == asset.id) == oldest)
            .collect();
    }

    match rule.selection_mode {
        SelectionMode::Sequential => {
            candidates.sort_by_key(|asset| asset.id);
            let previous = recent_asset_ids.first();
            candidates
                .iter()
                .find(|asset| previous.is_none_or(|id| asset.id > *id))
                .or_else(|| candidates.first())
                .copied()
        }
        SelectionMode::Random => {
            let mut rng = StdRng::seed_from_u64(seed);
            candidates.shuffle(&mut rng);
            let index = rng.gen_range(0..candidates.len().max(1));
            candidates.get(index).copied()
        }
    }
}

#[cfg(test)]
mod tests {
    use chrono::Utc;

    use super::*;
    use crate::{CandidateSource, Placement, RuleTrigger};

    fn rule(priority: i32, target: &str) -> RotationRule {
        RotationRule {
            id: Uuid::new_v4(),
            name: "test".into(),
            enabled: true,
            priority,
            target_display_ids: vec![target.into()],
            triggers: vec![RuleTrigger::OnStartup],
            sources: vec![CandidateSource::LocalLibrary],
            selection_mode: SelectionMode::Random,
            avoid_recent_count: 10,
            placement: Placement::Fill,
            updated_at: Utc::now(),
            deleted_at: None,
        }
    }

    #[test]
    fn higher_priority_rule_wins_for_display() {
        let low = rule(1, "display-a");
        let high = rule(10, "display-a");
        let rules = vec![low, high.clone()];

        assert_eq!(resolve_rule(&rules, "display-a").unwrap().id, high.id);
        assert!(resolve_rule(&rules, "display-b").is_none());
    }

    fn asset(id: u128) -> Asset {
        Asset {
            id: Uuid::from_u128(id),
            kind: crate::AssetKind::Remote,
            content_hash: None,
            local_path: None,
            source_plugin_id: None,
            source_item_id: None,
            source_page_url: None,
            title: None,
            description: None,
            width: 1920,
            height: 1080,
            mime_type: None,
            tags: vec![],
            content_rating: crate::ContentRating::Safe,
            attribution: None,
            metadata: Default::default(),
            created_at: Utc::now(),
            updated_at: Utc::now(),
            deleted_at: None,
            hidden_at: None,
        }
    }

    #[test]
    fn hidden_assets_are_excluded_from_rule_candidates() {
        let rule = rule(0, "display-a");
        let mut hidden = asset(1);
        hidden.hidden_at = Some(Utc::now());
        assert!(!hidden.is_available());
        let visible = asset(2);
        let assets = [hidden, visible.clone()];
        assert_eq!(
            choose_candidate(&rule, &assets, &[], 0).unwrap().id,
            visible.id
        );
    }

    #[test]
    fn sequential_selection_advances_and_wraps_without_recent_exclusion() {
        let mut rule = rule(0, "display-a");
        rule.selection_mode = SelectionMode::Sequential;
        rule.avoid_recent_count = 0;
        let assets = [asset(3), asset(1), asset(2)];
        let mut recent = Vec::new();
        for expected in [1, 2, 3, 1] {
            let selected = choose_candidate(&rule, &assets, &recent, 0).unwrap();
            assert_eq!(selected.id, Uuid::from_u128(expected));
            recent.insert(0, selected.id);
        }
    }

    #[test]
    fn recent_exclusion_uses_the_newest_history_entries() {
        let mut rule = rule(0, "display-a");
        rule.avoid_recent_count = 1;
        let assets = [asset(1), asset(2)];
        let recent = [Uuid::from_u128(1), Uuid::from_u128(2)];
        assert_eq!(
            choose_candidate(&rule, &assets, &recent, 0).unwrap().id,
            assets[1].id
        );
    }

    #[test]
    fn exhausted_exclusion_only_reopens_the_least_recently_used_candidate() {
        let mut rule = rule(0, "display-a");
        rule.avoid_recent_count = 10;
        let assets = [asset(1), asset(2), asset(3)];
        let mut recent = vec![
            assets[0].id,
            assets[1].id,
            assets[0].id,
            assets[2].id,
            assets[1].id,
        ];
        // Most recent occurrences matter; an old duplicate of image 2 does
        // not make it older than image 3, which has not been used since then.
        for expected in [3, 2, 1, 3] {
            let chosen = choose_candidate(&rule, &assets, &recent, 42).unwrap().id;
            assert_eq!(chosen, Uuid::from_u128(expected));
            recent.insert(0, chosen);
        }
        assert_eq!(rule.avoid_recent_count, 10);
    }

    #[test]
    fn exhausted_window_keeps_a_single_image_usable_and_sequential_order_stable() {
        let mut rule = rule(0, "display-a");
        rule.avoid_recent_count = 10;
        let single = [asset(1)];
        assert_eq!(
            choose_candidate(&rule, &single, &[single[0].id], 0)
                .unwrap()
                .id,
            single[0].id
        );
        rule.selection_mode = SelectionMode::Sequential;
        let assets = [asset(3), asset(1), asset(2)];
        let mut recent = vec![];
        for expected in [1, 2, 3, 1, 2] {
            let chosen = choose_candidate(&rule, &assets, &recent, 0).unwrap().id;
            assert_eq!(chosen, Uuid::from_u128(expected));
            recent.insert(0, chosen);
        }
    }
}
