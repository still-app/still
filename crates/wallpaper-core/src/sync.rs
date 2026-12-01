use std::collections::BTreeMap;

use crate::Favorite;

pub fn merge_favorites(local: &[Favorite], remote: &[Favorite]) -> Vec<Favorite> {
    let mut merged = BTreeMap::new();
    for favorite in local.iter().chain(remote) {
        merged
            .entry(favorite.asset_id)
            .and_modify(|current: &mut Favorite| {
                if favorite.updated_at > current.updated_at
                    || (favorite.updated_at == current.updated_at
                        && favorite.deleted_at.is_some()
                        && current.deleted_at.is_none())
                {
                    *current = favorite.clone();
                }
            })
            .or_insert_with(|| favorite.clone());
    }
    merged.into_values().collect()
}

#[cfg(test)]
mod tests {
    use chrono::{Duration, Utc};
    use uuid::Uuid;

    use super::*;

    #[test]
    fn newest_favorite_tombstone_wins() {
        let id = Uuid::new_v4();
        let then = Utc::now();
        let now = then + Duration::seconds(1);
        let local = Favorite {
            asset_id: id,
            updated_at: then,
            deleted_at: None,
        };
        let remote = Favorite {
            asset_id: id,
            updated_at: now,
            deleted_at: Some(now),
        };

        let result = merge_favorites(&[local], &[remote]);

        assert_eq!(result.len(), 1);
        assert_eq!(result[0].deleted_at, Some(now));
    }
}
