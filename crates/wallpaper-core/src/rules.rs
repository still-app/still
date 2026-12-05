use std::collections::{HashMap, HashSet};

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
    choose_candidate_with_order(rule, assets, recent_asset_ids, favorites, &[], seed, |_| {
        true
    })
}

pub fn choose_candidate_with_order<'a, F>(
    rule: &RotationRule,
    assets: &'a [Asset],
    recent_asset_ids: &[Uuid],
    favorites: &HashSet<Uuid>,
    gallery_order: &[Uuid],
    seed: u64,
    is_usable: F,
) -> Option<&'a Asset>
where
    F: FnMut(&Asset) -> bool,
{
    choose_candidate_with_sequence(
        rule,
        assets,
        recent_asset_ids,
        favorites,
        GallerySequence {
            order: gallery_order,
            cursor: None,
        },
        seed,
        is_usable,
    )
    .map(|(asset, _)| asset)
}

#[derive(Debug, Clone, Copy)]
pub struct GallerySequence<'a> {
    pub order: &'a [Uuid],
    pub cursor: Option<usize>,
}

pub fn choose_candidate_with_sequence<'a, F>(
    rule: &RotationRule,
    assets: &'a [Asset],
    recent_asset_ids: &[Uuid],
    favorites: &HashSet<Uuid>,
    sequence: GallerySequence<'_>,
    seed: u64,
    mut is_usable: F,
) -> Option<(&'a Asset, Option<usize>)>
where
    F: FnMut(&Asset) -> bool,
{
    let mut usable_cache: HashMap<Uuid, bool> = HashMap::new();
    let mut check_usable = |asset: &Asset| -> bool {
        *usable_cache
            .entry(asset.id)
            .or_insert_with(|| is_usable(asset))
    };

    if rule.selection_mode == SelectionMode::Sequential && !sequence.order.is_empty() {
        let by_id: HashMap<Uuid, &'a Asset> = assets
            .iter()
            .filter(|asset| asset.is_available())
            .map(|asset| (asset.id, asset))
            .collect();
        if by_id.is_empty() {
            return None;
        }
        let mut ordered = Vec::with_capacity(sequence.order.len().max(by_id.len()));
        let mut seen_non_favorites: HashSet<Uuid> = HashSet::new();
        let mut covered: HashSet<Uuid> = HashSet::new();
        for id in sequence.order {
            let Some(&asset) = by_id.get(id) else {
                continue;
            };
            if favorites.contains(id) {
                if ordered.last().is_some_and(|prev: &&Asset| prev.id == *id) {
                    continue;
                }
                ordered.push(asset);
                covered.insert(*id);
            } else if seen_non_favorites.insert(*id) {
                ordered.push(asset);
                covered.insert(*id);
            }
        }
        let mut remaining: Vec<&'a Asset> = by_id
            .into_values()
            .filter(|asset| !covered.contains(&asset.id))
            .collect();
        remaining.sort_by_key(|asset| asset.id);
        ordered.extend(remaining);
        if ordered.is_empty() {
            return None;
        }

        let len = ordered.len();
        let current_id = recent_asset_ids.first().copied();
        let recent_set: HashSet<Uuid> = recent_asset_ids.iter().copied().collect();
        let start_idx = sequence
            .cursor
            .filter(|&slot| slot < len && current_id.is_none_or(|cid| ordered[slot].id == cid))
            .or_else(|| current_id.and_then(|id| ordered.iter().position(|a| a.id == id)));
        let iter_indices = (0..len).map(move |step| match start_idx {
            Some(idx) => (idx + 1 + step) % len,
            None => step,
        });

        // Pass 1: skip already-applied non-favorites; favorited wallpapers remain eligible.
        for idx in iter_indices.clone() {
            let asset = ordered[idx];
            if Some(asset.id) != current_id
                && (favorites.contains(&asset.id) || !recent_set.contains(&asset.id))
                && check_usable(asset)
            {
                return Some((asset, Some(idx)));
            }
        }
        // Pass 2: once all non-favorites in the cycle were already applied, wrap cleanly.
        for idx in iter_indices {
            let asset = ordered[idx];
            if Some(asset.id) != current_id && check_usable(asset) {
                return Some((asset, Some(idx)));
            }
        }
        // Pass 3: single-asset library fallback.
        return ordered
            .into_iter()
            .enumerate()
            .find(|(_, asset)| check_usable(asset))
            .map(|(idx, asset)| (asset, Some(idx)));
    }

    let recent: HashSet<_> = recent_asset_ids
        .iter()
        .take(rule.avoid_recent_count)
        .copied()
        .collect();
    let pick_from_tier = |mut tier: Vec<&'a Asset>,
                          check_usable: &mut dyn FnMut(&Asset) -> bool|
     -> Option<&'a Asset> {
        if tier.is_empty() {
            return None;
        }
        match rule.selection_mode {
            SelectionMode::Sequential => {
                tier.sort_by_key(|asset| asset.id);
                let previous = recent_asset_ids.first();
                for &asset in tier
                    .iter()
                    .filter(|asset| previous.is_none_or(|id| asset.id > *id))
                {
                    if check_usable(asset) {
                        return Some(asset);
                    }
                }
                for &asset in &tier {
                    if previous.is_some_and(|id| asset.id <= *id) && check_usable(asset) {
                        return Some(asset);
                    }
                }
                None
            }
            SelectionMode::Random => {
                let mut rng = StdRng::seed_from_u64(seed);
                let fav_weight = u64::from(rule.favorite_weight.clamp(1, 10));
                if fav_weight > 1 && tier.iter().any(|asset| favorites.contains(&asset.id)) {
                    while !tier.is_empty() {
                        let total_weight: u64 = tier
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
                        let mut picked_index = None;
                        for (idx, candidate) in tier.iter().enumerate() {
                            let weight = if favorites.contains(&candidate.id) {
                                fav_weight
                            } else {
                                1
                            };
                            if pick < weight {
                                picked_index = Some(idx);
                                break;
                            }
                            pick -= weight;
                        }
                        let idx = picked_index?;
                        let chosen = tier.swap_remove(idx);
                        if check_usable(chosen) {
                            return Some(chosen);
                        }
                    }
                    return None;
                }
                tier.shuffle(&mut rng);
                let start = rng.gen_range(0..tier.len());
                for offset in 0..tier.len() {
                    let candidate = tier[(start + offset) % tier.len()];
                    if check_usable(candidate) {
                        return Some(candidate);
                    }
                }
                None
            }
        }
    };

    let primary_tier: Vec<_> = assets
        .iter()
        .filter(|asset| asset.is_available() && !recent.contains(&asset.id))
        .collect();
    if let Some(chosen) = pick_from_tier(primary_tier, &mut check_usable) {
        return Some((chosen, None));
    }

    let available: Vec<_> = assets.iter().filter(|asset| asset.is_available()).collect();
    if available.is_empty() {
        return None;
    }
    let mut ages: Vec<usize> = available
        .iter()
        .filter_map(|asset| recent_asset_ids.iter().position(|id| *id == asset.id))
        .collect();
    ages.sort_unstable_by(|a, b| b.cmp(a));
    ages.dedup();
    for age in ages {
        let tier: Vec<_> = available
            .iter()
            .copied()
            .filter(|asset| recent_asset_ids.iter().position(|id| *id == asset.id) == Some(age))
            .collect();
        if let Some(chosen) = pick_from_tier(tier, &mut check_usable) {
            return Some((chosen, None));
        }
    }
    None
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

    #[test]
    fn gallery_order_sequential_skips_applied_non_favorites_lazily_and_wraps() {
        let mut rule = rule(0, "display-a");
        rule.selection_mode = SelectionMode::Sequential;
        let a0 = asset(10);
        let a1_missing = asset(20);
        let a2_fav = asset(30);
        let a3 = asset(40);
        let a4_applied_non_fav = asset(50);
        let assets = [
            a4_applied_non_fav.clone(),
            a2_fav.clone(),
            a0.clone(),
            a3.clone(),
            a1_missing.clone(),
        ];
        let order = [
            a0.id,
            a1_missing.id,
            a2_fav.id,
            a3.id,
            a4_applied_non_fav.id,
        ];
        let favorites = HashSet::from([a2_fav.id]);
        // Most recent = a0 (index 0); a2_fav & a4 were applied before.
        let recent = [a0.id, a2_fav.id, a4_applied_non_fav.id];

        let mut probed = Vec::new();
        let chosen = choose_candidate_with_order(
            &rule,
            &assets,
            &recent,
            &favorites,
            &order,
            0,
            |candidate| {
                probed.push(candidate.id);
                candidate.id != a1_missing.id
            },
        )
        .unwrap();
        // Skips missing a1_missing, picks already-applied favorited a2_fav, and never probes a3/a4/a0!
        assert_eq!(chosen.id, a2_fav.id);
        assert_eq!(probed, vec![a1_missing.id, a2_fav.id]);

        // Advance to a2_fav with a3 unapplied and a4 already applied -> picks a3.
        let recent2 = [a2_fav.id, a0.id, a4_applied_non_fav.id];
        let chosen2 =
            choose_candidate_with_order(&rule, &assets, &recent2, &favorites, &order, 0, |c| {
                c.id != a1_missing.id
            })
            .unwrap();
        assert_eq!(chosen2.id, a3.id);

        // Once every non-favorite has been applied, remaining favorited items stay eligible first...
        let recent3 = [a4_applied_non_fav.id, a3.id, a2_fav.id, a0.id];
        let chosen3 =
            choose_candidate_with_order(&rule, &assets, &recent3, &favorites, &order, 0, |c| {
                c.id != a1_missing.id
            })
            .unwrap();
        assert_eq!(chosen3.id, a2_fav.id);

        // ...and without other favorites, Pass 2 wraps cleanly back to a0.
        let chosen4 = choose_candidate_with_order(
            &rule,
            &assets,
            &recent3,
            &HashSet::new(),
            &order,
            0,
            |c| c.id != a1_missing.id,
        )
        .unwrap();
        assert_eq!(chosen4.id, a0.id);
    }

    #[test]
    fn sequence_deduplicates_non_favorites_and_advances_cursor_across_repeated_favorites() {
        let mut rule = rule(0, "display-1");
        rule.selection_mode = SelectionMode::Sequential;
        rule.avoid_recent_count = 0;

        let fav = asset(10);
        let b = asset(20);
        let c = asset(30);
        let d = asset(40);
        let assets = [fav.clone(), b.clone(), c.clone(), d.clone()];
        let favorites = HashSet::from([fav.id]);
        // Non-favorite `b.id` is duplicated in the raw order, whereas `fav.id`
        // appears twice cleanly as an interleaved favorite slot.
        let order = [fav.id, b.id, b.id, c.id, fav.id, d.id];

        // At cursor 0 (fav), next is slot 1 (b).
        let (picked1, slot1) = choose_candidate_with_sequence(
            &rule,
            &assets,
            &[fav.id],
            &favorites,
            GallerySequence {
                order: &order,
                cursor: Some(0),
            },
            0,
            |_| true,
        )
        .unwrap();
        assert_eq!(picked1.id, b.id);
        assert_eq!(slot1, Some(1));

        // Duplicate b.id was deduplicated, so slot 2 is c.id!
        let (picked2, slot2) = choose_candidate_with_sequence(
            &rule,
            &assets,
            &[b.id, fav.id],
            &favorites,
            GallerySequence {
                order: &order,
                cursor: slot1,
            },
            0,
            |_| true,
        )
        .unwrap();
        assert_eq!(picked2.id, c.id);
        assert_eq!(slot2, Some(2));

        // Slot 3 is the second occurrence of fav.id!
        let (picked3, slot3) = choose_candidate_with_sequence(
            &rule,
            &assets,
            &[c.id, b.id, fav.id],
            &favorites,
            GallerySequence {
                order: &order,
                cursor: slot2,
            },
            0,
            |_| true,
        )
        .unwrap();
        assert_eq!(picked3.id, fav.id);
        assert_eq!(slot3, Some(3));

        // With cursor at slot 3 (second fav), next is slot 4 (d), NOT slot 1 (b)!
        let (picked4, slot4) = choose_candidate_with_sequence(
            &rule,
            &assets,
            &[fav.id, c.id, b.id],
            &favorites,
            GallerySequence {
                order: &order,
                cursor: slot3,
            },
            0,
            |_| true,
        )
        .unwrap();
        assert_eq!(picked4.id, d.id);
        assert_eq!(slot4, Some(4));
    }
}
