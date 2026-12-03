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
    choose_candidate_with_favorites(rule, assets, recent_asset_ids, &HashSet::new(), seed)
}

pub fn choose_candidate_with_favorites<'a>(
    rule: &RotationRule,
    assets: &'a [Asset],
    recent_asset_ids: &[Uuid],
    favorites: &HashSet<Uuid>,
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
            if candidates.is_empty() {
                return None;
            }
            let mut rng = StdRng::seed_from_u64(seed);
            let fav_weight = u64::from(rule.favorite_weight.clamp(1, 10));
            if fav_weight > 1 && candidates.iter().any(|asset| favorites.contains(&asset.id)) {
                let total_weight: u64 = candidates
                    .iter()
                    .map(|asset| {
                        if favorites.contains(&asset.id) {
                            fav_weight
                        } else {
                            1
                        }
                    })
                    .sum();
                let mut pick = rng.gen_range(0..total_weight);
                for candidate in candidates {
                    let weight = if favorites.contains(&candidate.id) {
                        fav_weight
                    } else {
                        1
                    };
                    if pick < weight {
                        return Some(candidate);
                    }
                    pick -= weight;
                }
                return None;
            }
            candidates.shuffle(&mut rng);
            let index = rng.gen_range(0..candidates.len());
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
            favorite_weight: 1,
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

    #[test]
    fn favorite_weight_biases_random_selection_toward_favorites() {
        let mut weighted = rule(0, "display-a");
        weighted.avoid_recent_count = 0;
        weighted.favorite_weight = 5;

        let fav = asset(1);
        let non_fav = asset(2);
        let assets = [fav.clone(), non_fav];
        let favorites = HashSet::from([fav.id]);

        let mut fav_hits = 0usize;
        for seed in 0..300u64 {
            let picked =
                choose_candidate_with_favorites(&weighted, &assets, &[], &favorites, seed).unwrap();
            if picked.id == fav.id {
                fav_hits += 1;
            }
        }
        // Expected ratio is 5/6 (~250/300); weighted sampling must strongly exceed 50%.
        assert!(
            fav_hits > 210,
            "expected > 210 favorite hits, got {fav_hits}"
        );

        // Legacy default weight (1) omits favorite_weight in serde and defaults back on parse.
        let mut default_rule = weighted.clone();
        default_rule.favorite_weight = 1;
        let json_default = serde_json::to_value(&default_rule).unwrap();
        assert!(json_default.get("favorite_weight").is_none());
        let parsed: RotationRule = serde_json::from_value(json_default).unwrap();
        assert_eq!(parsed.favorite_weight, 1);

        let mut invalid = default_rule;
        invalid.favorite_weight = 0;
        assert!(crate::automation::validate_rotation_rule(&invalid).is_err());
        invalid.favorite_weight = 11;
        assert!(crate::automation::validate_rotation_rule(&invalid).is_err());
    }
}
